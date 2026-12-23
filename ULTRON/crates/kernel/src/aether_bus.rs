//! Aether-Bus — shared-memory IPC.
//!
//! # What it is
//!
//! A **single-producer, single-consumer (SPSC)** byte ring in a memory-mapped
//! file, for passing frames between two processes on the same device — for
//! example from the "Jarvis Screen" broadcast extension to the Jarvis app
//! through their shared App Group container. It is **not** MPSC or MPMC:
//! exactly one producer and one consumer may be attached at a time, enforced
//! by owner locks in the header.
//!
//! # What it is not
//!
//! It is **not zero-copy**. The peer process is outside the kernel's trust
//! boundary, so the consumer copies each frame out of shared memory exactly
//! once and validates the private copy. Validating in place would let a
//! hostile peer change bytes between the check and the use (a "double
//! fetch").
//!
//! # Layout
//!
//! ```text
//! offset 0     header page (4096 bytes); every field is a u64 accessed atomically
//!   0   magic "AETHBUS1"      8  version           16 capacity (bytes, power of two)
//!   24  max_payload           32 init state (2 = ready, written last with Release)
//!   64  head  (producer)      72 producer owner (pid << 32 | nonce, 0 = free)
//!   128 tail  (consumer)      136 consumer owner
//! offset 4096  data region, `capacity` bytes
//! ```
//!
//! `head` and `tail` are absolute byte positions in the stream (they only
//! grow, wrapping at 2^64); the ring offset is `position mod capacity`.
//! Nothing in shared memory is a process-local pointer.
//!
//! # Frames
//!
//! Frames start at 16-byte-aligned positions:
//!
//! ```text
//! word 0: u32 len | u32 crc32 << 32     (len = 0xFFFF_FFFF marks padding to the end of the ring)
//! word 1: u64 position                   (must equal the consumer's tail: sequence check)
//! payload, zero-padded to a multiple of 16
//! crc32 = CRC-32(position_le || len_le || payload)
//! ```
//!
//! A frame never straddles the end of the ring: if it does not fit, the
//! producer writes a padding marker and continues at offset 0, so both the
//! marker and the frame are published together.
//!
//! # Memory ordering
//!
//! The producer writes the frame with relaxed atomic stores, then publishes
//! it with a `Release` store of `head`; the consumer `Acquire`-loads `head`
//! before reading. The consumer releases space with a `Release` store of
//! `tail`; the producer `Acquire`-loads `tail` before overwriting. These two
//! release/acquire pairs are the only synchronization the protocol needs.
//!
//! # Failure handling
//!
//! * Full / empty are ordinary results, never errors that lose data.
//! * A bad position, length, CRC or padding marker **poisons** the consumer:
//!   it returns [`BusError::Corrupt`] from then on instead of guessing where
//!   the next frame starts.
//! * A crashed producer or consumer leaves its owner lock set. A new process
//!   may take the role over only if the recorded process id no longer exists
//!   (`kill(pid, 0)` returns `ESRCH`), or after the host clears the lock with
//!   [`clear_owner`] having observed the exit itself (needed on iOS, where
//!   the sandbox may refuse `kill` probes).
//! * Positions survive restarts, so a restarted consumer resumes at the
//!   first unconsumed frame and a restarted producer appends after the last
//!   published one.
//!
//! # Platform notes
//!
//! A file-backed mapping works the same on macOS, iOS (App Group container)
//! and Linux. A peer that can truncate the file can make this process fault
//! with `SIGBUS`, so the file must live in a directory only the two trusted
//! processes can write — on iOS that is the App Group container.

use memmap2::MmapRaw;
use std::collections::HashMap;
use std::fmt;
use std::fs::OpenOptions;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

/// "AETHBUS1".
pub const MAGIC: u64 = u64::from_le_bytes(*b"AETHBUS1");
/// Layout version.
pub const VERSION: u64 = 1;
/// Size of the header page.
pub const HEADER_SIZE: u64 = 4096;
/// Size of a frame header.
pub const FRAME_HEADER: u64 = 16;
/// Frame alignment.
pub const FRAME_ALIGN: u64 = 16;
/// Smallest allowed data region.
pub const MIN_CAPACITY: u64 = 4096;
/// Largest allowed data region.
pub const MAX_CAPACITY: u64 = 1 << 30;

const PAD_MARKER: u32 = u32::MAX;
const STATE_READY: u64 = 2;

const OFF_MAGIC: u64 = 0;
const OFF_VERSION: u64 = 8;
const OFF_CAPACITY: u64 = 16;
const OFF_MAX_PAYLOAD: u64 = 24;
const OFF_INIT: u64 = 32;
const OFF_HEAD: u64 = 64;
const OFF_PRODUCER: u64 = 72;
const OFF_TAIL: u64 = 128;
const OFF_CONSUMER: u64 = 136;

/// Errors from the bus.
#[derive(Debug)]
pub enum BusError {
    /// The configuration is out of range.
    InvalidConfig(&'static str),
    /// The file is not a valid, initialized bus.
    InvalidLayout(&'static str),
    /// Another live process holds the producer role.
    ProducerBusy,
    /// Another live process holds the consumer role.
    ConsumerBusy,
    /// This handle's owner lock was cleared or taken over.
    OwnershipLost,
    /// The payload exceeds the configured maximum.
    PayloadTooLarge,
    /// No room for the frame right now.
    Full,
    /// Shared state is inconsistent; the consumer is poisoned.
    Corrupt(&'static str),
    /// Randomness for the owner nonce was unavailable.
    RandomnessUnavailable,
    /// File or mapping error.
    Io(std::io::Error),
}

impl fmt::Display for BusError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            BusError::InvalidConfig(w) => write!(f, "invalid bus configuration: {w}"),
            BusError::InvalidLayout(w) => write!(f, "invalid bus file: {w}"),
            BusError::ProducerBusy => f.write_str("producer role is held by a live process"),
            BusError::ConsumerBusy => f.write_str("consumer role is held by a live process"),
            BusError::OwnershipLost => f.write_str("bus ownership was lost"),
            BusError::PayloadTooLarge => f.write_str("payload exceeds max_payload"),
            BusError::Full => f.write_str("bus is full"),
            BusError::Corrupt(w) => write!(f, "corrupt bus: {w}"),
            BusError::RandomnessUnavailable => f.write_str("randomness unavailable"),
            BusError::Io(e) => write!(f, "bus I/O error: {e}"),
        }
    }
}

impl std::error::Error for BusError {}

impl From<std::io::Error> for BusError {
    fn from(e: std::io::Error) -> Self {
        BusError::Io(e)
    }
}

/// Which side of the bus.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    /// The writer.
    Producer,
    /// The reader.
    Consumer,
}

fn round16(n: u64) -> u64 {
    (n + (FRAME_ALIGN - 1)) & !(FRAME_ALIGN - 1)
}

fn frame_size(len: u64) -> u64 {
    FRAME_HEADER + round16(len)
}

fn frame_crc(position: u64, len: u32, payload: &[u8]) -> u32 {
    let mut h = crc32fast::Hasher::new();
    h.update(&position.to_le_bytes());
    h.update(&len.to_le_bytes());
    h.update(payload);
    h.finalize()
}

fn validate_config(capacity: u64, max_payload: u64) -> Result<(), &'static str> {
    if !capacity.is_power_of_two() || !(MIN_CAPACITY..=MAX_CAPACITY).contains(&capacity) {
        return Err("capacity must be a power of two between 4 KiB and 1 GiB");
    }
    if max_payload == 0 || max_payload >= u64::from(PAD_MARKER) {
        return Err("max_payload out of range");
    }
    // Guarantees an empty ring can always accept a maximum-size frame, even
    // after a padding marker (see try_send).
    if frame_size(max_payload) > capacity / 2 {
        return Err("a maximum-size frame must fit in half the capacity");
    }
    Ok(())
}

struct Mapping {
    map: MmapRaw,
    capacity: u64,
    max_payload: u64,
}

impl Mapping {
    /// The 8-byte atomic word at `byte_offset` in the mapping.
    fn word(&self, byte_offset: u64) -> &AtomicU64 {
        let end = byte_offset.checked_add(8).expect("offset overflow");
        assert!(
            byte_offset % 8 == 0 && end <= self.map.len() as u64,
            "bus word offset out of bounds"
        );
        // SAFETY: the assertion above guarantees the 8 bytes lie inside the
        // mapping and the offset is a multiple of 8; mmap returns page-aligned
        // memory, so the address is 8-byte aligned as AtomicU64 requires. The
        // mapping is read-write and lives as long as `self`, which bounds the
        // returned reference's lifetime. Every access to the shared region —
        // in this process and in peers using this module — is atomic, so
        // viewing these bytes as an AtomicU64 introduces no data race.
        unsafe { &*(self.map.as_mut_ptr().add(byte_offset as usize) as *const AtomicU64) }
    }

    fn data_word(&self, ring_offset: u64) -> &AtomicU64 {
        self.word(HEADER_SIZE + ring_offset)
    }

    fn write_data(&self, ring_offset: u64, bytes: &[u8]) {
        for (i, chunk) in bytes.chunks(8).enumerate() {
            let mut w = [0u8; 8];
            w[..chunk.len()].copy_from_slice(chunk);
            self.data_word(ring_offset + 8 * i as u64)
                .store(u64::from_ne_bytes(w), Ordering::Relaxed);
        }
    }

    fn read_data(&self, ring_offset: u64, len: usize) -> Vec<u8> {
        let words = len.div_ceil(8);
        let mut out = Vec::with_capacity(words * 8);
        for i in 0..words {
            let w = self
                .data_word(ring_offset + 8 * i as u64)
                .load(Ordering::Relaxed);
            out.extend_from_slice(&w.to_ne_bytes());
        }
        out.truncate(len);
        out
    }

    fn open(path: &Path) -> Result<Self, BusError> {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
            .open(path)?;
        let len = file.metadata()?.len();
        if !(HEADER_SIZE + MIN_CAPACITY..=HEADER_SIZE + MAX_CAPACITY).contains(&len) {
            return Err(BusError::InvalidLayout("file size out of range"));
        }
        let map = MmapRaw::map_raw(&file)?;
        if map.len() as u64 != len {
            return Err(BusError::InvalidLayout("mapping size mismatch"));
        }
        let mut m = Mapping {
            map,
            capacity: 0,
            max_payload: 0,
        };
        if m.word(OFF_INIT).load(Ordering::Acquire) != STATE_READY {
            return Err(BusError::InvalidLayout("not initialized"));
        }
        if m.word(OFF_MAGIC).load(Ordering::Relaxed) != MAGIC {
            return Err(BusError::InvalidLayout("bad magic"));
        }
        if m.word(OFF_VERSION).load(Ordering::Relaxed) != VERSION {
            return Err(BusError::InvalidLayout("unsupported version"));
        }
        // Read once and keep private copies: a peer changing these fields
        // later cannot affect bounds checks in this process.
        let capacity = m.word(OFF_CAPACITY).load(Ordering::Relaxed);
        let max_payload = m.word(OFF_MAX_PAYLOAD).load(Ordering::Relaxed);
        validate_config(capacity, max_payload).map_err(BusError::InvalidLayout)?;
        if HEADER_SIZE + capacity != len {
            return Err(BusError::InvalidLayout("capacity does not match file size"));
        }
        m.capacity = capacity;
        m.max_payload = max_payload;
        Ok(m)
    }

    fn owner_word(&self, role: Role) -> &AtomicU64 {
        match role {
            Role::Producer => self.word(OFF_PRODUCER),
            Role::Consumer => self.word(OFF_CONSUMER),
        }
    }
}

fn owner_token() -> Result<u64, BusError> {
    let mut nonce = [0u8; 4];
    getrandom::fill(&mut nonce).map_err(|_| BusError::RandomnessUnavailable)?;
    let nonce = u32::from_ne_bytes(nonce) | 1; // never zero
    let pid = rustix::process::getpid().as_raw_nonzero().get() as u32;
    Ok((u64::from(pid) << 32) | u64::from(nonce))
}

/// True only if the process recorded in an owner token provably no longer
/// exists. Any other answer (alive, permission denied) means "alive".
fn owner_is_dead(token: u64) -> bool {
    let pid = (token >> 32) as i32;
    match rustix::process::Pid::from_raw(pid) {
        None => true, // pid 0 or negative: not a real owner
        Some(pid) => matches!(
            rustix::process::test_kill_process(pid),
            Err(e) if e == rustix::io::Errno::SRCH
        ),
    }
}

fn acquire_role(m: &Mapping, role: Role) -> Result<u64, BusError> {
    let busy = match role {
        Role::Producer => BusError::ProducerBusy,
        Role::Consumer => BusError::ConsumerBusy,
    };
    let token = owner_token()?;
    let lock = m.owner_word(role);
    match lock.compare_exchange(0, token, Ordering::AcqRel, Ordering::Acquire) {
        Ok(_) => Ok(token),
        Err(current) if owner_is_dead(current) => lock
            .compare_exchange(current, token, Ordering::AcqRel, Ordering::Acquire)
            .map(|_| token)
            .map_err(|_| busy),
        Err(_) => Err(busy),
    }
}

/// Creates a new bus file (mode 0600). Fails if the file exists.
pub fn create(path: &Path, capacity: u64, max_payload: u64) -> Result<(), BusError> {
    validate_config(capacity, max_payload).map_err(BusError::InvalidConfig)?;
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
        .open(path)?;
    // set_len zero-fills: head, tail, owners and init state all start at 0.
    file.set_len(HEADER_SIZE + capacity)?;
    let map = MmapRaw::map_raw(&file)?;
    let m = Mapping {
        map,
        capacity,
        max_payload,
    };
    m.word(OFF_MAGIC).store(MAGIC, Ordering::Relaxed);
    m.word(OFF_VERSION).store(VERSION, Ordering::Relaxed);
    m.word(OFF_CAPACITY).store(capacity, Ordering::Relaxed);
    m.word(OFF_MAX_PAYLOAD)
        .store(max_payload, Ordering::Relaxed);
    // Published last: attachers that see READY also see the fields above.
    m.word(OFF_INIT).store(STATE_READY, Ordering::Release);
    m.map.flush()?;
    Ok(())
}

/// Host action: clears a role's owner lock, but only if it still holds the
/// exact token the host observed (compare-and-swap). Use it when the host
/// has itself observed the owning process exit. Returns whether it cleared.
pub fn clear_owner(path: &Path, role: Role, observed_token: u64) -> Result<bool, BusError> {
    let m = Mapping::open(path)?;
    Ok(m.owner_word(role)
        .compare_exchange(observed_token, 0, Ordering::AcqRel, Ordering::Acquire)
        .is_ok())
}

/// Reads a role's current owner token (0 if free), for diagnostics and
/// [`clear_owner`].
pub fn owner_token_of(path: &Path, role: Role) -> Result<u64, BusError> {
    let m = Mapping::open(path)?;
    Ok(m.owner_word(role).load(Ordering::Acquire))
}

/// The writing side.
pub struct Producer {
    m: Arc<Mapping>,
    token: u64,
    head: u64,
}

impl fmt::Debug for Producer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Producer")
            .field("head", &self.head)
            .finish_non_exhaustive()
    }
}

impl Producer {
    /// Attaches as the producer.
    pub fn attach(path: &Path) -> Result<Self, BusError> {
        let m = Mapping::open(path)?;
        let token = acquire_role(&m, Role::Producer)?;
        let head = m.word(OFF_HEAD).load(Ordering::Acquire);
        Ok(Self {
            m: Arc::new(m),
            token,
            head,
        })
    }

    /// Largest payload this bus accepts.
    pub fn max_payload(&self) -> u64 {
        self.m.max_payload
    }

    /// Publishes one frame, or returns [`BusError::Full`] without writing.
    pub fn try_send(&mut self, payload: &[u8]) -> Result<(), BusError> {
        let m = &*self.m;
        let len = payload.len() as u64;
        if len > m.max_payload {
            return Err(BusError::PayloadTooLarge);
        }
        if m.owner_word(Role::Producer).load(Ordering::Acquire) != self.token {
            return Err(BusError::OwnershipLost);
        }
        let cap = m.capacity;
        let tail = m.word(OFF_TAIL).load(Ordering::Acquire);
        let used = self.head.wrapping_sub(tail);
        if used > cap || used % FRAME_ALIGN != 0 {
            return Err(BusError::Corrupt("tail is inconsistent with head"));
        }
        let size = frame_size(len);
        let offset = self.head & (cap - 1);
        let contiguous = cap - offset;
        let pad = if size > contiguous { contiguous } else { 0 };
        // used <= cap, pad <= cap and size <= cap / 2, so no overflow.
        if used + pad + size > cap {
            return Err(BusError::Full);
        }
        if pad > 0 {
            m.data_word(offset)
                .store(u64::from(PAD_MARKER), Ordering::Relaxed);
            m.data_word(offset + 8).store(self.head, Ordering::Relaxed);
            self.head = self.head.wrapping_add(pad);
        }
        let offset = self.head & (cap - 1);
        // len <= max_payload < u32::MAX, checked by validate_config.
        let len32 = len as u32;
        let crc = frame_crc(self.head, len32, payload);
        m.data_word(offset)
            .store(u64::from(len32) | (u64::from(crc) << 32), Ordering::Relaxed);
        m.data_word(offset + 8).store(self.head, Ordering::Relaxed);
        m.write_data(offset + FRAME_HEADER, payload);
        self.head = self.head.wrapping_add(size);
        // Publish the padding marker (if any) and the frame together.
        m.word(OFF_HEAD).store(self.head, Ordering::Release);
        Ok(())
    }
}

impl Drop for Producer {
    fn drop(&mut self) {
        // Release the role only if we still own it.
        let _ = self.m.owner_word(Role::Producer).compare_exchange(
            self.token,
            0,
            Ordering::AcqRel,
            Ordering::Acquire,
        );
    }
}

/// The reading side.
pub struct Consumer {
    m: Arc<Mapping>,
    token: u64,
    tail: u64,
    poisoned: Option<&'static str>,
}

impl fmt::Debug for Consumer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Consumer")
            .field("tail", &self.tail)
            .field("poisoned", &self.poisoned)
            .finish_non_exhaustive()
    }
}

impl Consumer {
    /// Attaches as the consumer.
    pub fn attach(path: &Path) -> Result<Self, BusError> {
        let m = Mapping::open(path)?;
        let token = acquire_role(&m, Role::Consumer)?;
        let tail = m.word(OFF_TAIL).load(Ordering::Acquire);
        Ok(Self {
            m: Arc::new(m),
            token,
            tail,
            poisoned: None,
        })
    }

    fn poison(&mut self, why: &'static str) -> Result<Option<Vec<u8>>, BusError> {
        self.poisoned = Some(why);
        Err(BusError::Corrupt(why))
    }

    /// Takes the next frame, `Ok(None)` if the bus is empty.
    pub fn try_recv(&mut self) -> Result<Option<Vec<u8>>, BusError> {
        if let Some(why) = self.poisoned {
            return Err(BusError::Corrupt(why));
        }
        if self.m.owner_word(Role::Consumer).load(Ordering::Acquire) != self.token {
            return Err(BusError::OwnershipLost);
        }
        let m = Arc::clone(&self.m);
        let cap = m.capacity;
        loop {
            let head = m.word(OFF_HEAD).load(Ordering::Acquire);
            if head == self.tail {
                return Ok(None);
            }
            let avail = head.wrapping_sub(self.tail);
            if avail > cap || avail % FRAME_ALIGN != 0 {
                return self.poison("head is inconsistent with tail");
            }
            let offset = self.tail & (cap - 1);
            let w0 = m.data_word(offset).load(Ordering::Relaxed);
            let position = m.data_word(offset + 8).load(Ordering::Relaxed);
            let len = (w0 & 0xFFFF_FFFF) as u32;
            let crc = (w0 >> 32) as u32;
            if position != self.tail {
                return self.poison("frame position does not match the stream position");
            }
            if len == PAD_MARKER {
                let contiguous = cap - offset;
                if crc != 0 || contiguous > avail {
                    return self.poison("invalid padding marker");
                }
                self.tail = self.tail.wrapping_add(contiguous);
                m.word(OFF_TAIL).store(self.tail, Ordering::Release);
                continue;
            }
            if u64::from(len) > m.max_payload {
                return self.poison("payload length exceeds max_payload");
            }
            let size = frame_size(u64::from(len));
            if size > avail || size > cap - offset {
                return self.poison("frame extends past published data");
            }
            let payload = m.read_data(offset + FRAME_HEADER, len as usize);
            if frame_crc(self.tail, len, &payload) != crc {
                return self.poison("frame checksum mismatch");
            }
            self.tail = self.tail.wrapping_add(size);
            m.word(OFF_TAIL).store(self.tail, Ordering::Release);
            return Ok(Some(payload));
        }
    }
}

impl Drop for Consumer {
    fn drop(&mut self) {
        let _ = self.m.owner_word(Role::Consumer).compare_exchange(
            self.token,
            0,
            Ordering::AcqRel,
            Ordering::Acquire,
        );
    }
}

/// Why a context page operation failed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PageError {
    /// Zero pages requested.
    ZeroPages,
    /// No contiguous run of that many free pages.
    Exhausted,
    /// The allocation was already released.
    AlreadyReleased,
    /// No such allocation was ever made.
    UnknownAllocation,
    /// The allocation belongs to another owner.
    NotOwner,
}

/// A contiguous run of context pages owned by one agent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PageAllocation {
    id: u64,
    first: u32,
    count: u32,
}

impl PageAllocation {
    /// Allocation id.
    pub fn id(&self) -> u64 {
        self.id
    }
    /// First page index.
    pub fn first(&self) -> u32 {
        self.first
    }
    /// Number of pages.
    pub fn count(&self) -> u32 {
        self.count
    }
    /// Byte range of the allocation for pages of `page_size` bytes.
    pub fn byte_range(&self, page_size: u64) -> std::ops::Range<u64> {
        let start = u64::from(self.first) * page_size;
        start..start + u64::from(self.count) * page_size
    }
}

struct PageState {
    owners: Vec<Option<u64>>,
    allocations: HashMap<u64, (String, u32, u32)>,
    next_id: u64,
}

/// Allocator for fixed-size context pages (for example, chunks of a model's
/// context cache). Allocations are contiguous and never overlap; only the
/// owner can release one, exactly once.
pub struct ContextPagePool {
    state: Mutex<PageState>,
}

impl fmt::Debug for ContextPagePool {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ContextPagePool").finish_non_exhaustive()
    }
}

impl ContextPagePool {
    /// A pool of `total_pages` free pages.
    pub fn new(total_pages: u32) -> Self {
        Self {
            state: Mutex::new(PageState {
                owners: vec![None; total_pages as usize],
                allocations: HashMap::new(),
                next_id: 1,
            }),
        }
    }

    /// Allocates `count` contiguous pages for `owner` (first fit).
    pub fn allocate(&self, owner: &str, count: u32) -> Result<PageAllocation, PageError> {
        if count == 0 {
            return Err(PageError::ZeroPages);
        }
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let n = count as usize;
        let mut run = 0usize;
        let mut start = None;
        for (i, owner) in st.owners.iter().enumerate() {
            if owner.is_none() {
                run += 1;
                if run == n {
                    start = Some(i + 1 - n);
                    break;
                }
            } else {
                run = 0;
            }
        }
        let first = start.ok_or(PageError::Exhausted)?;
        let id = st.next_id;
        st.next_id += 1;
        for slot in &mut st.owners[first..first + n] {
            *slot = Some(id);
        }
        // first + n <= total <= u32::MAX, so these casts are lossless.
        st.allocations
            .insert(id, (owner.to_owned(), first as u32, count));
        Ok(PageAllocation {
            id,
            first: first as u32,
            count,
        })
    }

    /// Releases an allocation. Only its owner may, and only once.
    pub fn release(&self, owner: &str, allocation_id: u64) -> Result<(), PageError> {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let (first, count) = match st.allocations.get(&allocation_id) {
            None if allocation_id > 0 && allocation_id < st.next_id => {
                return Err(PageError::AlreadyReleased)
            }
            None => return Err(PageError::UnknownAllocation),
            Some((o, _, _)) if o != owner => return Err(PageError::NotOwner),
            Some((_, f, c)) => (*f as usize, *c as usize),
        };
        st.allocations.remove(&allocation_id);
        for slot in &mut st.owners[first..first + count] {
            *slot = None;
        }
        Ok(())
    }

    /// The allocation id owning `page`, if any.
    pub fn owner_of(&self, page: u32) -> Option<u64> {
        let st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.owners.get(page as usize).copied().flatten()
    }

    /// Number of free pages.
    pub fn free_pages(&self) -> usize {
        let st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.owners.iter().filter(|o| o.is_none()).count()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_validation() {
        assert!(validate_config(4096, 1000).is_ok());
        assert!(validate_config(4095, 10).is_err());
        assert!(validate_config(4096, 0).is_err());
        assert!(validate_config(4096, 2048).is_err());
        assert!(validate_config(1 << 31, 10).is_err());
    }

    #[test]
    fn round_trip_in_one_process() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("bus");
        create(&path, 4096, 512).unwrap();
        let mut p = Producer::attach(&path).unwrap();
        let mut c = Consumer::attach(&path).unwrap();
        assert!(c.try_recv().unwrap().is_none());
        p.try_send(b"hello").unwrap();
        p.try_send(b"").unwrap();
        assert_eq!(c.try_recv().unwrap().unwrap(), b"hello");
        assert_eq!(c.try_recv().unwrap().unwrap(), b"");
        assert!(c.try_recv().unwrap().is_none());
    }
}
