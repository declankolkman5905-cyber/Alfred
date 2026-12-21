//! Durable spend accounting for Throttle.
//!
//! The store is intentionally single-writer: an exclusive advisory lock is
//! held for the lifetime of a Throttle instance. A second instance cannot
//! quietly start with a stale spend window. Pending reservations are charged
//! at their full reserved amount on recovery, because the external request may
//! have happened before the process died.

use crate::clock::WallClock;
use rustix::fs::{flock, FlockOperation};
use std::collections::{HashMap, VecDeque};
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

const MAGIC: &[u8; 16] = b"ULTRON-SPEND-V1\0";
const MAX_BYTES: u64 = 8 * 1024 * 1024;
const MAX_ENTRIES: usize = 200_000;
const NANOS_PER_SECOND: u64 = 1_000_000_000;
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Debug)]
pub(crate) struct SpendSnapshot {
    pub high_water_secs: u64,
    pub next_reservation_id: u64,
    pub circuit_open: bool,
    /// Settled (or conservatively recovered) spend, (Unix seconds, micro-dollars).
    pub events: VecDeque<(u64, u64)>,
    /// Reservations whose external operation may still be in flight.
    pub pending: HashMap<u64, u64>,
}

impl Default for SpendSnapshot {
    fn default() -> Self {
        Self {
            high_water_secs: 0,
            next_reservation_id: 1,
            circuit_open: false,
            events: VecDeque::new(),
            pending: HashMap::new(),
        }
    }
}

pub(crate) struct SpendStore {
    path: PathBuf,
    state: Mutex<SpendSnapshot>,
    // Holding this descriptor keeps the exclusive lock until the Throttle is dropped.
    _lock: File,
}

impl SpendStore {
    pub(crate) fn open(
        path: &Path,
        wall_clock: &dyn WallClock,
        spend_window_nanos: u64,
        max_spend_micros: u64,
    ) -> std::io::Result<(Self, SpendSnapshot)> {
        if !path.is_absolute() {
            return Err(invalid("spend state path must be absolute"));
        }
        let parent = path.parent().ok_or_else(|| invalid("spend state path has no parent"))?;
        let parent_meta = std::fs::symlink_metadata(parent)?;
        if !parent_meta.is_dir() || parent_meta.mode() & 0o777 != 0o700 {
            return Err(permission("spend state directory must be a real private directory (mode 0700)"));
        }
        if std::fs::canonicalize(parent)? != parent {
            return Err(invalid("spend state directory must be canonical and symlink-free"));
        }
        let name = path.file_name().ok_or_else(|| invalid("spend state path has no filename"))?;
        let lock_path = parent.join(format!(".{}.lock", name.to_string_lossy()));
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
            .open(&lock_path)?;
        validate_private_file(&lock, "spend state lock")?;
        flock(&lock, FlockOperation::NonBlockingLockExclusive)
            .map_err(|_| permission("spend state is already in use or cannot be locked"))?;

        let store = Self {
            path: path.to_path_buf(),
            state: Mutex::new(SpendSnapshot::default()),
            _lock: lock,
        };

        let mut snapshot = {
            let mut file = store.open_file()?;
            store.read_snapshot(&mut file)?
        };
        let wall_now = wall_clock
            .unix_seconds()
            .ok_or_else(|| invalid("wall clock is unavailable for spend accounting"))?;
        let now = snapshot.high_water_secs.max(wall_now);
        snapshot.high_water_secs = now;

        // An interrupted request is charged at its full reservation and
        // starts a fresh window at recovery time. This deliberately errs on
        // the side of under-spending rather than silently refunding a call.
        for amount in snapshot.pending.values().copied() {
            if amount > 0 {
                snapshot.events.push_back((now, amount));
            }
        }
        snapshot.pending.clear();
        prune(&mut snapshot.events, now, spend_window_nanos);
        if window_spend(&snapshot.events) > u128::from(max_spend_micros) {
            snapshot.circuit_open = true;
        }
        if snapshot.next_reservation_id == 0 {
            snapshot.next_reservation_id = 1;
        }
        store.write_snapshot(&snapshot)?;
        *store.state.lock().map_err(|_| other("spend state lock poisoned"))? = snapshot.clone();
        Ok((store, snapshot))
    }

    pub(crate) fn snapshot(&self) -> Result<SpendSnapshot, ()> {
        self.state.lock().map(|state| state.clone()).map_err(|_| ())
    }

    /// Apply a transaction to a copy, sync it to disk, and only then publish
    /// it in memory. A failed write never produces a successful reservation.
    pub(crate) fn update(
        &self,
        operation: impl FnOnce(&mut SpendSnapshot) -> Result<(), ()>,
    ) -> Result<(), ()> {
        let mut current = self.state.lock().map_err(|_| ())?;
        let mut next = current.clone();
        operation(&mut next)?;
        self.write_snapshot(&next).map_err(|_| ())?;
        *current = next;
        Ok(())
    }

    fn open_file(&self) -> std::io::Result<File> {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
            .open(&self.path)?;
        validate_private_file(&file, "spend state")?;
        if file.metadata()?.len() > MAX_BYTES {
            return Err(std::io::Error::new(std::io::ErrorKind::FileTooLarge, "spend state exceeds size limit"));
        }
        Ok(file)
    }

    fn read_snapshot(&self, file: &mut File) -> std::io::Result<SpendSnapshot> {
        file.seek(SeekFrom::Start(0))?;
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes)?;
        if bytes.is_empty() {
            return Ok(SpendSnapshot::default());
        }
        if bytes.len() < 45 || &bytes[..16] != MAGIC {
            return Err(data_error("invalid spend state header"));
        }
        let content_len = bytes.len() - 4;
        let expected_crc = u32::from_be_bytes(
            bytes[content_len..]
                .try_into()
                .map_err(|_| data_error("invalid spend state checksum"))?,
        );
        if crc32fast::hash(&bytes[..content_len]) != expected_crc {
            return Err(data_error("spend state checksum mismatch"));
        }
        let mut offset = 16usize;
        let high_water_secs = take_u64(&bytes, &mut offset, content_len)?;
        let next_reservation_id = take_u64(&bytes, &mut offset, content_len)?;
        let circuit_open = match take_u8(&bytes, &mut offset, content_len)? {
            0 => false,
            1 => true,
            _ => return Err(data_error("invalid circuit-breaker value")),
        };
        let event_count = take_u32(&bytes, &mut offset, content_len)? as usize;
        let pending_count = take_u32(&bytes, &mut offset, content_len)? as usize;
        if event_count > MAX_ENTRIES || pending_count > MAX_ENTRIES {
            return Err(data_error("spend state entry limit exceeded"));
        }
        let expected_len = offset
            .checked_add(event_count.checked_add(pending_count).ok_or_else(|| data_error("entry count overflow"))?
                .checked_mul(16).ok_or_else(|| data_error("spend state length overflow"))?)
            .ok_or_else(|| data_error("spend state length overflow"))?;
        if expected_len != content_len {
            return Err(data_error("spend state length mismatch"));
        }

        let mut events = VecDeque::with_capacity(event_count);
        for _ in 0..event_count {
            let timestamp = take_u64(&bytes, &mut offset, content_len)?;
            let amount = take_u64(&bytes, &mut offset, content_len)?;
            if timestamp > high_water_secs || amount == 0 {
                return Err(data_error("invalid spend event"));
            }
            if events.back().is_some_and(|(previous, _)| *previous > timestamp) {
                return Err(data_error("spend events are not ordered"));
            }
            events.push_back((timestamp, amount));
        }
        let mut pending = HashMap::with_capacity(pending_count);
        let mut max_id = 0u64;
        for _ in 0..pending_count {
            let id = take_u64(&bytes, &mut offset, content_len)?;
            let amount = take_u64(&bytes, &mut offset, content_len)?;
            if id == 0 || amount == 0 || pending.insert(id, amount).is_some() {
                return Err(data_error("invalid pending spend reservation"));
            }
            max_id = max_id.max(id);
        }
        if next_reservation_id == 0 || next_reservation_id <= max_id {
            return Err(data_error("invalid next reservation identifier"));
        }
        Ok(SpendSnapshot {
            high_water_secs,
            next_reservation_id,
            circuit_open,
            events,
            pending,
        })
    }

    fn write_snapshot(&self, snapshot: &SpendSnapshot) -> std::io::Result<()> {
        if snapshot.events.len() > MAX_ENTRIES || snapshot.pending.len() > MAX_ENTRIES {
            return Err(std::io::Error::new(std::io::ErrorKind::FileTooLarge, "spend state entry limit exceeded"));
        }
        let mut bytes = Vec::with_capacity(
            45 + (snapshot.events.len() + snapshot.pending.len()).saturating_mul(16),
        );
        bytes.extend_from_slice(MAGIC);
        bytes.extend_from_slice(&snapshot.high_water_secs.to_be_bytes());
        bytes.extend_from_slice(&snapshot.next_reservation_id.to_be_bytes());
        bytes.push(u8::from(snapshot.circuit_open));
        bytes.extend_from_slice(&(snapshot.events.len() as u32).to_be_bytes());
        bytes.extend_from_slice(&(snapshot.pending.len() as u32).to_be_bytes());
        for (timestamp, amount) in &snapshot.events {
            bytes.extend_from_slice(&timestamp.to_be_bytes());
            bytes.extend_from_slice(&amount.to_be_bytes());
        }
        let mut pending: Vec<_> = snapshot.pending.iter().collect();
        pending.sort_unstable_by_key(|(id, _)| **id);
        for (id, amount) in pending {
            bytes.extend_from_slice(&id.to_be_bytes());
            bytes.extend_from_slice(&amount.to_be_bytes());
        }
        let checksum = crc32fast::hash(&bytes);
        bytes.extend_from_slice(&checksum.to_be_bytes());
        if bytes.len() as u64 > MAX_BYTES {
            return Err(std::io::Error::new(std::io::ErrorKind::FileTooLarge, "spend state exceeds size limit"));
        }

        let mut suffix = [0u8; 8];
        getrandom::fill(&mut suffix).map_err(|_| other("randomness unavailable for spend-state update"))?;
        let name = self.path.file_name().unwrap_or_default().to_string_lossy();
        let temp_path = self.path.with_file_name(format!(
            ".{name}.{}.{}.tmp",
            std::process::id(),
            u64::from_be_bytes(suffix),
        ));
        let mut temp = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
            .open(&temp_path)?;
        if let Err(error) = temp.write_all(&bytes).and_then(|_| temp.sync_all()) {
            let _ = std::fs::remove_file(&temp_path);
            return Err(error);
        }
        drop(temp);
        if let Err(error) = std::fs::rename(&temp_path, &self.path) {
            let _ = std::fs::remove_file(&temp_path);
            return Err(error);
        }
        let parent = self.path.parent().ok_or_else(|| invalid("spend state path has no parent"))?;
        File::open(parent)?.sync_all()?;
        Ok(())
    }
}

fn validate_private_file(file: &File, label: &str) -> std::io::Result<()> {
    let meta = file.metadata()?;
    if !meta.is_file() || meta.mode() & 0o077 != 0 || meta.mode() & 0o600 != 0o600 || meta.nlink() != 1 {
        return Err(permission(&format!("{label} must be an owner-only regular file")));
    }
    Ok(())
}

fn prune(events: &mut VecDeque<(u64, u64)>, now_secs: u64, window_nanos: u64) {
    let now_nanos = u128::from(now_secs) * u128::from(NANOS_PER_SECOND);
    while let Some(&(timestamp, _)) = events.front() {
        let age = now_nanos.saturating_sub(u128::from(timestamp) * u128::from(NANOS_PER_SECOND));
        if age >= u128::from(window_nanos) {
            events.pop_front();
        } else {
            break;
        }
    }
}

fn window_spend(events: &VecDeque<(u64, u64)>) -> u128 {
    events.iter().map(|&(_, amount)| u128::from(amount)).sum()
}

fn take_u8(bytes: &[u8], offset: &mut usize, end: usize) -> std::io::Result<u8> {
    if *offset >= end { return Err(data_error("truncated spend state")); }
    let value = bytes[*offset];
    *offset += 1;
    Ok(value)
}

fn take_u32(bytes: &[u8], offset: &mut usize, end: usize) -> std::io::Result<u32> {
    if offset.saturating_add(4) > end { return Err(data_error("truncated spend state")); }
    let value = u32::from_be_bytes(bytes[*offset..*offset + 4].try_into().map_err(|_| data_error("invalid spend state integer"))?);
    *offset += 4;
    Ok(value)
}

fn take_u64(bytes: &[u8], offset: &mut usize, end: usize) -> std::io::Result<u64> {
    if offset.saturating_add(8) > end { return Err(data_error("truncated spend state")); }
    let value = u64::from_be_bytes(bytes[*offset..*offset + 8].try_into().map_err(|_| data_error("invalid spend state integer"))?);
    *offset += 8;
    Ok(value)
}

fn invalid(message: &str) -> std::io::Error {
    std::io::Error::new(std::io::ErrorKind::InvalidInput, message)
}
fn permission(message: &str) -> std::io::Error {
    std::io::Error::new(std::io::ErrorKind::PermissionDenied, message)
}
fn data_error(message: &str) -> std::io::Error {
    std::io::Error::new(std::io::ErrorKind::InvalidData, message)
}
fn other(message: &str) -> std::io::Error {
    std::io::Error::other(message)
}
