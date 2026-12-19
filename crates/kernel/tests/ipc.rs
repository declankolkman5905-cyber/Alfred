//! Aether-Bus IPC tests: single-process, multi-thread and multi-process
//! (the test binary re-executes itself as the peer process). No test
//! sleeps; waiting is done by spinning with `yield_now` on an observable
//! condition, or by waiting for a child process to exit.

use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Barrier};
use std::thread;

use ultron_kernel::aether_bus::{
    self, BusError, Consumer, ContextPagePool, PageError, Producer, Role, HEADER_SIZE,
};

// Header word offsets, as documented in the aether_bus module.
const OFF_HEAD: u64 = 64;
const OFF_PRODUCER: u64 = 72;

const CHILD_ENV: &str = "ULTRON_AETHER_CHILD";
const PATH_ENV: &str = "ULTRON_AETHER_PATH";
const START_ENV: &str = "ULTRON_AETHER_START";
const COUNT_ENV: &str = "ULTRON_AETHER_COUNT";

/// Deterministic message `i`: 8-byte index plus 0–700 derived bytes.
fn payload(i: u64) -> Vec<u8> {
    let len = (i.wrapping_mul(2_654_435_761) % 701) as usize;
    let mut v = i.to_le_bytes().to_vec();
    v.extend((0..len).map(|k| (i as u8).wrapping_add(k as u8)));
    v
}

fn new_bus(dir: &Path, capacity: u64, max_payload: u64) -> PathBuf {
    let p = dir.join("bus");
    aether_bus::create(&p, capacity, max_payload).unwrap();
    p
}

fn poke(path: &Path, offset: u64, bytes: &[u8]) {
    let f = std::fs::OpenOptions::new().write(true).open(path).unwrap();
    f.write_at(bytes, offset).unwrap();
}

fn send_blocking(p: &mut Producer, msg: &[u8]) {
    loop {
        match p.try_send(msg) {
            Ok(()) => return,
            Err(BusError::Full) => thread::yield_now(),
            Err(e) => panic!("send failed: {e}"),
        }
    }
}

fn assert_corrupt(r: Result<Option<Vec<u8>>, BusError>) {
    assert!(
        matches!(r, Err(BusError::Corrupt(_))),
        "expected Corrupt, got {r:?}"
    );
}

#[test]
fn empty_bus_yields_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut c = Consumer::attach(&p).unwrap();
    assert!(c.try_recv().unwrap().is_none());
    assert!(c.try_recv().unwrap().is_none());
}

#[test]
fn full_bus_refuses_without_losing_data() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    // 1008-byte payloads make 1024-byte frames: four fill the ring exactly.
    let msgs: Vec<Vec<u8>> = (0..5u8).map(|i| vec![i; 1008]).collect();
    for m in &msgs[..4] {
        tx.try_send(m).unwrap();
    }
    assert!(matches!(tx.try_send(&msgs[4]), Err(BusError::Full)));
    assert!(matches!(
        tx.try_send(&[0u8; 1025]),
        Err(BusError::PayloadTooLarge)
    ));
    assert_eq!(rx.try_recv().unwrap().unwrap(), msgs[0]);
    tx.try_send(&msgs[4]).unwrap();
    for m in &msgs[1..] {
        assert_eq!(&rx.try_recv().unwrap().unwrap(), m);
    }
    assert!(rx.try_recv().unwrap().is_none());
}

#[test]
fn wraparound_preserves_order_and_content() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    let (mut sent, mut got) = (0u64, 0u64);
    while got < 20_000 {
        // Fill until full, then drain a varying number of frames.
        while sent < 20_000 && tx.try_send(&payload(sent)).is_ok() {
            sent += 1;
        }
        for _ in 0..=(sent % 3) {
            match rx.try_recv().unwrap() {
                Some(m) => {
                    assert_eq!(m, payload(got), "message {got}");
                    got += 1;
                }
                None => break,
            }
        }
    }
    assert!(rx.try_recv().unwrap().is_none());
}

#[test]
fn corrupt_checksum_poisons_the_consumer() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    tx.try_send(b"hello world").unwrap();
    poke(&p, HEADER_SIZE + 16, b"J");
    assert_corrupt(rx.try_recv());
    // Poisoned for good: a later valid frame is not delivered either.
    tx.try_send(b"valid").unwrap();
    assert_corrupt(rx.try_recv());
}

#[test]
fn invalid_lengths_poison_the_consumer() {
    // Larger than max_payload.
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    tx.try_send(b"hello").unwrap();
    poke(&p, HEADER_SIZE, &2000u32.to_le_bytes());
    assert_corrupt(rx.try_recv());

    // Within max_payload but past the published data.
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    tx.try_send(b"hello").unwrap();
    poke(&p, HEADER_SIZE, &900u32.to_le_bytes());
    assert_corrupt(rx.try_recv());
}

#[test]
fn forged_positions_and_markers_are_rejected() {
    // Frame position does not match the stream position.
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    tx.try_send(b"hello").unwrap();
    poke(&p, HEADER_SIZE + 8, &4096u64.to_ne_bytes());
    assert_corrupt(rx.try_recv());

    // Head claims more data than the ring holds, or is misaligned.
    for forged_head in [4096u64 + 16, 8] {
        let dir = tempfile::tempdir().unwrap();
        let p = new_bus(dir.path(), 4096, 1024);
        let mut rx = Consumer::attach(&p).unwrap();
        poke(&p, OFF_HEAD, &forged_head.to_ne_bytes());
        assert_corrupt(rx.try_recv());
    }

    // A padding marker with a non-zero checksum field.
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut rx = Consumer::attach(&p).unwrap();
    let mut word0 = u32::MAX.to_le_bytes().to_vec();
    word0.extend_from_slice(&1u32.to_le_bytes());
    poke(&p, HEADER_SIZE, &word0);
    poke(&p, OFF_HEAD, &16u64.to_ne_bytes());
    assert_corrupt(rx.try_recv());
}

#[test]
fn roles_are_exclusive() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let tx = Producer::attach(&p).unwrap();
    assert!(matches!(Producer::attach(&p), Err(BusError::ProducerBusy)));
    let rx = Consumer::attach(&p).unwrap();
    assert!(matches!(Consumer::attach(&p), Err(BusError::ConsumerBusy)));
    drop(tx);
    drop(rx);
    Producer::attach(&p).unwrap();
    Consumer::attach(&p).unwrap();
}

#[test]
fn stale_owner_locks_are_taken_over_only_from_dead_processes() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut child = Command::new("/usr/bin/true").spawn().unwrap();
    let dead_pid = u64::from(child.id());
    child.wait().unwrap();
    poke(&p, OFF_PRODUCER, &((dead_pid << 32) | 1).to_ne_bytes());
    drop(Producer::attach(&p).expect("lock of an exited process is reclaimable"));

    let live = (u64::from(std::process::id()) << 32) | 7;
    poke(&p, OFF_PRODUCER, &live.to_ne_bytes());
    assert!(matches!(Producer::attach(&p), Err(BusError::ProducerBusy)));
    assert_eq!(
        aether_bus::owner_token_of(&p, Role::Producer).unwrap(),
        live
    );
    // The host clears it only with the exact token it observed.
    assert!(!aether_bus::clear_owner(&p, Role::Producer, live + 1).unwrap());
    assert!(aether_bus::clear_owner(&p, Role::Producer, live).unwrap());
    Producer::attach(&p).unwrap();
}

#[test]
fn ownership_loss_stops_the_old_handle() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let token = aether_bus::owner_token_of(&p, Role::Producer).unwrap();
    assert!(aether_bus::clear_owner(&p, Role::Producer, token).unwrap());
    let _new = Producer::attach(&p).unwrap();
    assert!(matches!(tx.try_send(b"x"), Err(BusError::OwnershipLost)));
}

#[test]
fn invalid_files_are_rejected() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    assert!(matches!(
        aether_bus::create(&p, 4096, 1024),
        Err(BusError::Io(_))
    ));
    assert!(matches!(
        aether_bus::create(&dir.path().join("b2"), 5000, 10),
        Err(BusError::InvalidConfig(_))
    ));
    let junk = dir.path().join("junk");
    std::fs::write(&junk, vec![0u8; 8192]).unwrap();
    assert!(matches!(
        Consumer::attach(&junk),
        Err(BusError::InvalidLayout(_))
    ));
    let link = dir.path().join("link");
    std::os::unix::fs::symlink(&p, &link).unwrap();
    assert!(
        Consumer::attach(&link).is_err(),
        "symlinks are not followed"
    );
    poke(&p, 0, b"XXXXXXXX");
    assert!(matches!(
        Consumer::attach(&p),
        Err(BusError::InvalidLayout(_))
    ));
}

#[test]
fn threads_transfer_under_contention() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 4096, 1024);
    let mut tx = Producer::attach(&p).unwrap();
    let mut rx = Consumer::attach(&p).unwrap();
    const N: u64 = 50_000;
    let start = Arc::new(Barrier::new(2));
    let s2 = Arc::clone(&start);
    let producer = thread::spawn(move || {
        s2.wait();
        for i in 0..N {
            send_blocking(&mut tx, &payload(i));
        }
    });
    start.wait();
    let mut got = 0;
    while got < N {
        match rx.try_recv().unwrap() {
            Some(m) => {
                assert_eq!(m, payload(got));
                got += 1;
            }
            None => thread::yield_now(),
        }
    }
    producer.join().unwrap();
    assert!(rx.try_recv().unwrap().is_none());
}

/// Entry point for the child processes the tests below spawn. A normal
/// test run does nothing here.
#[test]
fn child_process_entry() {
    let Ok(mode) = std::env::var(CHILD_ENV) else {
        return;
    };
    let path = PathBuf::from(std::env::var(PATH_ENV).unwrap());
    let start: u64 = std::env::var(START_ENV).unwrap().parse().unwrap();
    let count: u64 = std::env::var(COUNT_ENV).unwrap().parse().unwrap();
    let mut tx = Producer::attach(&path).unwrap();
    for i in start..start + count {
        send_blocking(&mut tx, &payload(i));
    }
    if mode == "produce_then_crash" {
        // Exit without releasing the producer lock, as a crash would.
        std::mem::forget(tx);
        std::process::exit(0);
    }
}

fn spawn_child(mode: &str, path: &Path, start: u64, count: u64) -> Child {
    Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "child_process_entry", "--test-threads=1"])
        .env(CHILD_ENV, mode)
        .env(PATH_ENV, path)
        .env(START_ENV, start.to_string())
        .env(COUNT_ENV, count.to_string())
        .stdout(Stdio::null())
        .spawn()
        .unwrap()
}

fn receive(rx: &mut Consumer, child: &mut Child, from: u64, count: u64) {
    let mut next = from;
    while next < from + count {
        match rx.try_recv().unwrap() {
            Some(m) => {
                assert_eq!(m, payload(next), "message {next}");
                next += 1;
            }
            None => {
                if let Some(status) = child.try_wait().unwrap() {
                    // The child is gone; whatever it published is visible now.
                    if rx.try_recv().unwrap().is_none() {
                        panic!(
                            "child exited ({status}) after {} of {count} messages",
                            next - from
                        );
                    }
                    continue;
                }
                thread::yield_now();
            }
        }
    }
}

#[test]
fn processes_transfer_concurrently() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 1 << 16, 1024);
    let mut rx = Consumer::attach(&p).unwrap();
    let mut child = spawn_child("produce", &p, 0, 20_000);
    receive(&mut rx, &mut child, 0, 20_000);
    assert!(child.wait().unwrap().success());
    assert!(rx.try_recv().unwrap().is_none());
    assert_eq!(
        aether_bus::owner_token_of(&p, Role::Producer).unwrap(),
        0,
        "clean exit releases the lock"
    );
}

#[test]
fn restarts_resume_exactly_where_they_stopped() {
    let dir = tempfile::tempdir().unwrap();
    let p = new_bus(dir.path(), 1 << 20, 1024);

    // A producer process publishes 300 messages and dies holding its lock.
    let mut first = spawn_child("produce_then_crash", &p, 0, 300);
    assert!(first.wait().unwrap().success());
    assert_ne!(aether_bus::owner_token_of(&p, Role::Producer).unwrap(), 0);

    // The consumer restarts midway and continues at the first unread frame.
    let mut rx = Consumer::attach(&p).unwrap();
    receive(&mut rx, &mut first, 0, 100);
    drop(rx);
    let mut rx = Consumer::attach(&p).unwrap();
    receive(&mut rx, &mut first, 100, 200);
    assert!(rx.try_recv().unwrap().is_none());

    // A new producer process takes over the dead owner's lock and appends.
    let mut second = spawn_child("produce", &p, 300, 300);
    receive(&mut rx, &mut second, 300, 300);
    assert!(second.wait().unwrap().success());
    assert!(rx.try_recv().unwrap().is_none());
}

#[test]
fn context_pages_never_overlap_and_release_is_checked() {
    let pool = ContextPagePool::new(16);
    let a = pool.allocate("x", 4).unwrap();
    let b = pool.allocate("y", 8).unwrap();
    assert_eq!((a.first(), b.first()), (0, 4));
    assert_eq!(pool.allocate("x", 5), Err(PageError::Exhausted));
    assert_eq!(pool.allocate("x", 0), Err(PageError::ZeroPages));
    assert_eq!(pool.release("y", a.id()), Err(PageError::NotOwner));
    pool.release("x", a.id()).unwrap();
    assert_eq!(pool.release("x", a.id()), Err(PageError::AlreadyReleased));
    assert_eq!(pool.release("x", 999), Err(PageError::UnknownAllocation));
    assert_eq!(pool.owner_of(0), None);
    assert_eq!(pool.owner_of(4), Some(b.id()));
    let c = pool.allocate("z", 4).unwrap();
    assert_eq!(c.first(), 0);
    assert_eq!(c.byte_range(4096), 0..16_384);
    assert_eq!(pool.free_pages(), 4);
}

#[test]
fn context_pages_respect_fragmentation() {
    let pool = ContextPagePool::new(10);
    let _a = pool.allocate("o", 3).unwrap();
    let b = pool.allocate("o", 3).unwrap();
    let _c = pool.allocate("o", 3).unwrap();
    pool.release("o", b.id()).unwrap();
    // Four pages are free (3..6 and 9) but no four are contiguous.
    assert_eq!(pool.free_pages(), 4);
    assert_eq!(pool.allocate("o", 4), Err(PageError::Exhausted));
    assert_eq!(pool.allocate("o", 3).unwrap().first(), 3);
}

#[test]
fn concurrent_page_allocation_never_overlaps() {
    let pool = Arc::new(ContextPagePool::new(1000));
    let n = 32;
    let barrier = Arc::new(Barrier::new(n));
    let handles: Vec<_> = (0..n)
        .map(|i| {
            let (pool, barrier) = (Arc::clone(&pool), Arc::clone(&barrier));
            thread::spawn(move || {
                let owner = format!("agent-{i}");
                barrier.wait();
                let mut mine = Vec::new();
                for _ in 0..20 {
                    if let Ok(a) = pool.allocate(&owner, 7) {
                        mine.push(a);
                    }
                }
                (owner, mine)
            })
        })
        .collect();
    let all: Vec<_> = handles.into_iter().map(|h| h.join().unwrap()).collect();
    let mut seen = vec![false; 1000];
    let mut total = 0;
    for (_, allocs) in &all {
        for a in allocs {
            for page in a.first()..a.first() + a.count() {
                assert!(!seen[page as usize], "page {page} allocated twice");
                seen[page as usize] = true;
                assert_eq!(pool.owner_of(page), Some(a.id()));
            }
            total += a.count();
        }
    }
    assert_eq!(total, 994, "142 seven-page runs fit in 1000 pages");
    for (owner, allocs) in &all {
        for a in allocs {
            pool.release(owner, a.id()).unwrap();
        }
    }
    assert_eq!(pool.free_pages(), 1000);
}
