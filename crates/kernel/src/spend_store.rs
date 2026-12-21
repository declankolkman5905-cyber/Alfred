//! Durable rolling spend accounting for Throttle.
//!
//! The store holds an exclusive advisory lock for the lifetime of one
//! Throttle. When the app restarts, previous spend is conservatively rebased
//! to the restart time for a full rolling window. Any in-flight reservation
//! is charged at its reserved amount and opens the circuit breaker for owner
//! review. This avoids trusting wall-clock jumps to erase a spend window.

use rustix::fs::{flock, FlockOperation, OFlags};
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

const MAGIC: &[u8; 16] = b"ULTRON-SPEND-V1\0";
const MAX_BYTES: u64 = 8 * 1024 * 1024;
const MAX_ENTRIES: usize = 200_000;

static LOCAL_OPEN_PATHS: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();

struct LocalPathLock(PathBuf);

impl LocalPathLock {
    fn acquire(path: PathBuf) -> std::io::Result<Self> {
        let paths = LOCAL_OPEN_PATHS.get_or_init(|| Mutex::new(HashSet::new()));
        let mut paths = paths
            .lock()
            .map_err(|_| other("local spend-state lock poisoned"))?;
        if !paths.insert(path.clone()) {
            return Err(permission(
                "spend state already has a live instance in this process",
            ));
        }
        Ok(Self(path))
    }
}

impl Drop for LocalPathLock {
    fn drop(&mut self) {
        match LOCAL_OPEN_PATHS.get() {
            Some(paths) => match paths.lock() {
                Ok(mut paths) => {
                    paths.remove(&self.0);
                }
                Err(_) => {}
            },
            None => {}
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SpendSnapshot {
    pub high_water_secs: u64,
    pub next_reservation_id: u64,
    pub circuit_open: bool,
    /// Settled spend events, as (Unix seconds, micro-dollars).
    pub events: VecDeque<(u64, u64)>,
    /// Reservations that may have reached the provider, keyed by reservation id.
    /// Zero-valued reservations are also retained to prevent identifier reuse.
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
    // Kept open to retain the exclusive lock until this store is dropped.
    _lock: File,
    _local_path_lock: LocalPathLock,
}

impl SpendStore {
    /// Opens a private spend journal and performs conservative crash recovery.
    pub(crate) fn open(
        path: &Path,
        wall_now: u64,
        max_spend_micros: u64,
    ) -> std::io::Result<(Self, SpendSnapshot)> {
        if !path.is_absolute() {
            return Err(invalid("spend state path must be absolute"));
        }
        let parent = path
            .parent()
            .ok_or_else(|| invalid("spend state path has no parent"))?;
        let parent_meta = std::fs::symlink_metadata(parent)?;
        if !parent_meta.is_dir()
            || parent_meta.file_type().is_symlink()
            || parent_meta.mode() & 0o7777 != 0o700
        {
            return Err(permission(
                "spend state directory must be a real private directory (mode 0700)",
            ));
        }
        if std::fs::canonicalize(parent)? != parent {
            return Err(invalid(
                "spend state directory must be canonical and symlink-free",
            ));
        }

        let name = path
            .file_name()
            .ok_or_else(|| invalid("spend state path has no filename"))?;
        let canonical_path = parent.join(name);
        let local_path_lock = LocalPathLock::acquire(canonical_path.clone())?;
        let lock_path = parent.join(format!(".{}.lock", name.to_string_lossy()));
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(OFlags::NOFOLLOW.bits() as i32)
            .open(&lock_path)?;
        validate_private_file(&lock, "spend state lock")?;
        flock(&lock, FlockOperation::NonBlockingLockExclusive)
            .map_err(|_| permission("spend state is already in use or cannot be locked"))?;

        let store = Self {
            path: canonical_path,
            state: Mutex::new(SpendSnapshot::default()),
            _lock: lock,
            _local_path_lock: local_path_lock,
        };

        let journal_existed = match std::fs::symlink_metadata(&store.path) {
            Ok(_) => true,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
            Err(error) => return Err(error),
        };
        let mut snapshot = {
            let mut file = store.open_file()?;
            store.read_snapshot(&mut file, journal_existed)?
        };
        let recovery_time = snapshot.high_water_secs.max(wall_now);

        // Never let a forward wall-clock jump erase old spend during restart.
        // Rebase all historic events to the recovery instant so they remain
        // counted for a complete window after this process starts.
        snapshot.events = snapshot
            .events
            .iter()
            .map(|(_, amount)| (recovery_time, *amount))
            .collect();

        // A crash may have occurred after the provider accepted a request but
        // before settle() committed its actual cost. Charge the full reservation
        // and require owner review before any new spend is admitted.
        let had_pending_spend = snapshot.pending.values().any(|amount| *amount > 0);
        for amount in snapshot.pending.values().copied() {
            if amount > 0 {
                snapshot.events.push_back((recovery_time, amount));
            }
        }
        snapshot.pending.clear();
        snapshot.high_water_secs = recovery_time;
        snapshot.circuit_open |=
            had_pending_spend || window_spend(&snapshot.events) > u128::from(max_spend_micros);
        if snapshot.next_reservation_id == 0 {
            return Err(data_error("invalid next reservation identifier"));
        }
        if snapshot.events.len() > MAX_ENTRIES {
            return Err(data_error("spend state entry limit exceeded"));
        }

        store.write_snapshot(&snapshot)?;
        *store
            .state
            .lock()
            .map_err(|_| other("spend state lock poisoned"))? = snapshot.clone();
        Ok((store, snapshot))
    }

    pub(crate) fn snapshot(&self) -> std::io::Result<SpendSnapshot> {
        self.state
            .lock()
            .map(|state| state.clone())
            .map_err(|_| other("spend state lock poisoned"))
    }

    /// Atomically persists a full snapshot before publishing it in memory.
    pub(crate) fn commit(&self, next: SpendSnapshot) -> std::io::Result<()> {
        let mut current = self
            .state
            .lock()
            .map_err(|_| other("spend state lock poisoned"))?;
        // Detect external replacement or corruption rather than overwriting
        // the journal with a stale in-memory copy.
        let mut file = self.open_file()?;
        let on_disk = self.read_snapshot(&mut file, true)?;
        if on_disk != *current {
            return Err(data_error("spend state journal changed outside this process"));
        }
        self.write_snapshot(&next)?;
        *current = next;
        Ok(())
    }

    fn open_file(&self) -> std::io::Result<File> {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(OFlags::NOFOLLOW.bits() as i32)
            .open(&self.path)?;
        validate_private_file(&file, "spend state")?;
        if file.metadata()?.len() > MAX_BYTES {
            return Err(std::io::Error::new(
                std::io::ErrorKind::FileTooLarge,
                "spend state exceeds size limit",
            ));
        }
        Ok(file)
    }

    fn read_snapshot(
        &self,
        file: &mut File,
        journal_existed: bool,
    ) -> std::io::Result<SpendSnapshot> {
        file.seek(SeekFrom::Start(0))?;
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes)?;
        if bytes.is_empty() {
            return if journal_existed {
                Err(data_error("existing spend journal is empty"))
            } else {
                Ok(SpendSnapshot::default())
            };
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
        let total_entries = event_count
            .checked_add(pending_count)
            .ok_or_else(|| data_error("spend state entry count overflow"))?;
        let expected_len = offset
            .checked_add(
                total_entries
                    .checked_mul(16)
                    .ok_or_else(|| data_error("spend state length overflow"))?,
            )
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
            if events
                .back()
                .is_some_and(|(previous, _)| *previous > timestamp)
            {
                return Err(data_error("spend events are not ordered"));
            }
            events.push_back((timestamp, amount));
        }

        let mut pending = HashMap::with_capacity(pending_count);
        let mut max_id = 0u64;
        for _ in 0..pending_count {
            let id = take_u64(&bytes, &mut offset, content_len)?;
            let amount = take_u64(&bytes, &mut offset, content_len)?;
            if id == 0 || pending.insert(id, amount).is_some() {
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
            return Err(std::io::Error::new(
                std::io::ErrorKind::FileTooLarge,
                "spend state entry limit exceeded",
            ));
        }
        let capacity = 45usize.saturating_add(
            snapshot
                .events
                .len()
                .saturating_add(snapshot.pending.len())
                .saturating_mul(16),
        );
        let mut bytes = Vec::with_capacity(capacity);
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
            return Err(std::io::Error::new(
                std::io::ErrorKind::FileTooLarge,
                "spend state exceeds size limit",
            ));
        }

        let mut suffix = [0u8; 8];
        getrandom::fill(&mut suffix)
            .map_err(|_| other("randomness unavailable for spend state"))?;
        let name = self
            .path
            .file_name()
            .ok_or_else(|| invalid("spend state path has no filename"))?;
        let temp_path = self.path.with_file_name(format!(
            ".{}.{}.{}.tmp",
            name.to_string_lossy(),
            std::process::id(),
            u64::from_be_bytes(suffix),
        ));
        let mut temp = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(OFlags::NOFOLLOW.bits() as i32)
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
        let parent = self
            .path
            .parent()
            .ok_or_else(|| invalid("spend state path has no parent"))?;
        File::open(parent)?.sync_all()?;
        Ok(())
    }
}

fn validate_private_file(file: &File, label: &str) -> std::io::Result<()> {
    let meta = file.metadata()?;
    if !meta.is_file() || meta.mode() & 0o7777 != 0o600 || meta.nlink() != 1 {
        return Err(permission(&format!(
            "{label} must be an owner-only regular file (mode 0600)"
        )));
    }
    Ok(())
}

fn window_spend(events: &VecDeque<(u64, u64)>) -> u128 {
    events.iter().map(|&(_, amount)| u128::from(amount)).sum()
}

fn take_u8(bytes: &[u8], offset: &mut usize, end: usize) -> std::io::Result<u8> {
    if *offset >= end {
        return Err(data_error("truncated spend state"));
    }
    let value = bytes[*offset];
    *offset += 1;
    Ok(value)
}

fn take_u32(bytes: &[u8], offset: &mut usize, end: usize) -> std::io::Result<u32> {
    if offset.saturating_add(4) > end {
        return Err(data_error("truncated spend state"));
    }
    let value = u32::from_be_bytes(
        bytes[*offset..*offset + 4]
            .try_into()
            .map_err(|_| data_error("invalid spend state integer"))?,
    );
    *offset += 4;
    Ok(value)
}

fn take_u64(bytes: &[u8], offset: &mut usize, end: usize) -> std::io::Result<u64> {
    if offset.saturating_add(8) > end {
        return Err(data_error("truncated spend state"));
    }
    let value = u64::from_be_bytes(
        bytes[*offset..*offset + 8]
            .try_into()
            .map_err(|_| data_error("invalid spend state integer"))?,
    );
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn private_path(dir: &tempfile::TempDir) -> PathBuf {
        let root = dir.path().canonicalize().unwrap();
        std::fs::set_permissions(&root, std::fs::Permissions::from_mode(0o700)).unwrap();
        root.join("spend-state.bin")
    }

    #[test]
    fn recovery_rebases_spend_and_charges_interrupted_reservations() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_path(&dir);
        let (store, _) = SpendStore::open(&path, 10_000, 1_000_000).unwrap();
        let mut snapshot = store.snapshot().unwrap();
        snapshot.events.push_back((10_000, 300_000));
        snapshot.pending.insert(1, 400_000);
        snapshot.next_reservation_id = 2;
        store.commit(snapshot).unwrap();
        drop(store);

        let (reopened, state) = SpendStore::open(&path, 5_000, 1_000_000).unwrap();
        assert_eq!(state.high_water_secs, 10_000);
        assert!(state.pending.is_empty());
        assert!(state.circuit_open);
        assert_eq!(
            state.events.iter().map(|(_, amount)| *amount).sum::<u64>(),
            700_000
        );
        assert!(state
            .events
            .iter()
            .all(|(timestamp, _)| *timestamp == 10_000));
        drop(reopened);
    }

    #[test]
    fn an_existing_empty_journal_fails_closed() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_path(&dir);
        std::fs::write(&path, []).unwrap();
        std::fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o600))
            .unwrap();
        assert!(SpendStore::open(&path, 10_000, 1_000_000).is_err());
    }

    #[test]
    fn tampered_journal_is_not_overwritten_by_a_stale_snapshot() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_path(&dir);
        let (store, snapshot) = SpendStore::open(&path, 10_000, 1_000_000).unwrap();
        std::fs::write(&path, b"corrupted by another writer").unwrap();
        std::fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o600))
            .unwrap();
        assert!(store.commit(snapshot).is_err());
        assert_eq!(
            std::fs::read(&path).unwrap(),
            b"corrupted by another writer"
        );
    }

    #[test]
    fn lock_is_exclusive_and_released_on_drop() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_path(&dir);
        let (first, _) = SpendStore::open(&path, 10_000, 1_000_000).unwrap();
        assert!(SpendStore::open(&path, 10_000, 1_000_000).is_err());
        drop(first);
        assert!(SpendStore::open(&path, 10_000, 1_000_000).is_ok());
    }

    #[test]
    fn corrupt_journal_and_unsafe_parent_fail_closed() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_path(&dir);
        std::fs::write(&path, b"not a spend journal").unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        assert!(SpendStore::open(&path, 10_000, 1_000_000).is_err());

        let public = tempfile::tempdir().unwrap();
        let public_path = public.path().canonicalize().unwrap().join("state.bin");
        std::fs::set_permissions(
            public_path.parent().unwrap(),
            std::fs::Permissions::from_mode(0o755),
        )
        .unwrap();
        assert!(SpendStore::open(&public_path, 10_000, 1_000_000).is_err());
    }
}
