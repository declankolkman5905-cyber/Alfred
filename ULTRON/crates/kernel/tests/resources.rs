//! Throttle resource-governance tests. Time comes from a ManualClock, so the
//! rolling-window tests are exact and never sleep.

use std::sync::{Arc, Barrier};
use std::thread;

use ultron_kernel::clock::ManualClock;
use ultron_kernel::throttle::{ReservationId, Resources, Throttle, ThrottleError, ThrottleLimits};

const WINDOW: u64 = 60_000_000_000;

fn limits() -> ThrottleLimits {
    ThrottleLimits {
        max_context_tokens: 200_000,
        max_vram_mb: 8_192,
        max_agent_slots: 4,
        max_spend_micros: 5_000_000,
        spend_window_nanos: WINDOW,
    }
}

fn setup() -> (Throttle, ManualClock) {
    let clock = ManualClock::new(0, 1_000);
    (Throttle::new(limits(), Arc::new(clock.clone())), clock)
}

fn ctx(n: u64) -> Resources {
    Resources {
        context_tokens: n,
        ..Default::default()
    }
}
fn vram(n: u64) -> Resources {
    Resources {
        vram_mb: n,
        ..Default::default()
    }
}
fn slots(n: u64) -> Resources {
    Resources {
        agent_slots: n,
        ..Default::default()
    }
}
fn spend(n: u64) -> Resources {
    Resources {
        spend_micros: n,
        ..Default::default()
    }
}

/// (constructor, limit, error when exceeded)
type LimitCase = (fn(u64) -> Resources, u64, ThrottleError);

#[test]
fn each_limit_holds_exactly_at_its_boundary() {
    let cases: [LimitCase; 4] = [
        (ctx, 200_000, ThrottleError::ContextTokensExhausted),
        (vram, 8_192, ThrottleError::VramExhausted),
        (slots, 4, ThrottleError::AgentSlotsExhausted),
        (spend, 5_000_000, ThrottleError::SpendExhausted),
    ];
    for (make, limit, err) in cases {
        let (t, _) = setup();
        let lease = t.register_agent("jarvis");
        let id = t.reserve(&lease, 1, make(limit)).unwrap();
        assert_eq!(t.reserve(&lease, 2, make(1)), Err(err));
        t.release(&lease, id).unwrap();
        // One unit over the limit in a single request is refused outright.
        assert_eq!(t.reserve(&lease, 3, make(limit + 1)), Err(err));
        t.reserve(&lease, 4, make(limit)).unwrap();
    }
}

#[test]
fn failed_admission_changes_nothing() {
    let (t, _) = setup();
    let lease = t.register_agent("jarvis");
    t.reserve(
        &lease,
        1,
        Resources {
            context_tokens: 150_000,
            vram_mb: 4_000,
            agent_slots: 1,
            spend_micros: 1_000,
        },
    )
    .unwrap();
    let before = t.usage();
    // Fits three limits, breaks one: nothing may be applied.
    let r = t.reserve(
        &lease,
        2,
        Resources {
            context_tokens: 10_000,
            vram_mb: 5_000,
            agent_slots: 1,
            spend_micros: 1_000,
        },
    );
    assert_eq!(r, Err(ThrottleError::VramExhausted));
    assert_eq!(t.usage(), before);
    // The failed request did not consume its idempotency key.
    t.reserve(&lease, 2, ctx(10_000)).unwrap();
    assert_eq!(
        t.reserve(&lease, 3, Resources::default()),
        Err(ThrottleError::EmptyReservation)
    );
}

#[test]
fn rolling_spend_window_boundary_is_exact() {
    let (t, clock) = setup();
    let lease = t.register_agent("jarvis");
    clock.set_mono(10 * WINDOW);
    let id = t.reserve(&lease, 1, spend(5_000_000)).unwrap();
    t.settle(&lease, id, 5_000_000).unwrap();
    assert_eq!(t.usage().window_spend_micros, 5_000_000);
    assert!(
        !t.usage().circuit_open,
        "spending exactly the limit is not an overspend"
    );

    clock.set_mono(11 * WINDOW - 1);
    assert_eq!(
        t.reserve(&lease, 2, spend(1)),
        Err(ThrottleError::SpendExhausted)
    );
    clock.set_mono(11 * WINDOW);
    let id = t.reserve(&lease, 3, spend(5_000_000)).unwrap();
    assert_eq!(t.usage().window_spend_micros, 0);
    t.release(&lease, id).unwrap();
}

#[test]
fn reserved_spend_counts_against_the_window() {
    let (t, _) = setup();
    let a = t.register_agent("a");
    let b = t.register_agent("b");
    t.reserve(&a, 1, spend(3_000_000)).unwrap();
    assert_eq!(
        t.reserve(&b, 1, spend(2_000_001)),
        Err(ThrottleError::SpendExhausted)
    );
    t.reserve(&b, 2, spend(2_000_000)).unwrap();
}

#[test]
fn overspend_opens_the_circuit_until_the_owner_resets_it() {
    let (t, _) = setup();
    let lease = t.register_agent("jarvis");
    let id = t.reserve(&lease, 1, spend(1_000)).unwrap();
    t.settle(&lease, id, 2_500).unwrap();
    let u = t.usage();
    assert!(u.circuit_open);
    assert_eq!(u.window_spend_micros, 2_500, "the real spend is recorded");
    assert_eq!(
        t.reserve(&lease, 2, spend(1)),
        Err(ThrottleError::CircuitOpen)
    );
    // Work that spends nothing (local model, VRAM only) can continue.
    t.reserve(&lease, 3, vram(512)).unwrap();
    t.reset_circuit();
    t.reserve(&lease, 4, spend(1_000)).unwrap();
}

#[test]
fn spend_beyond_the_window_limit_opens_the_circuit() {
    let (t, _) = setup();
    let lease = t.register_agent("jarvis");
    let a = t.reserve(&lease, 1, spend(4_000_000)).unwrap();
    let b = t.reserve(&lease, 2, spend(1_000_000)).unwrap();
    t.settle(&lease, a, 4_000_000).unwrap();
    assert!(!t.usage().circuit_open);
    t.settle(&lease, b, 1_000_001).unwrap();
    assert!(t.usage().circuit_open);
}

#[test]
fn arithmetic_overflow_is_refused() {
    let clock = ManualClock::new(0, 0);
    let t = Throttle::new(
        ThrottleLimits {
            max_context_tokens: u64::MAX,
            max_vram_mb: u64::MAX,
            max_agent_slots: u64::MAX,
            max_spend_micros: u64::MAX,
            spend_window_nanos: WINDOW,
        },
        Arc::new(clock),
    );
    let lease = t.register_agent("jarvis");
    t.reserve(&lease, 1, ctx(u64::MAX - 1)).unwrap();
    assert_eq!(t.reserve(&lease, 2, ctx(2)), Err(ThrottleError::Overflow));
    t.reserve(&lease, 3, spend(u64::MAX)).unwrap();
    assert_eq!(t.reserve(&lease, 4, spend(1)), Err(ThrottleError::Overflow));
    assert_eq!(t.usage().context_tokens, u64::MAX - 1);
}

#[test]
fn duplicate_reservations_are_refused() {
    let (t, _) = setup();
    let lease = t.register_agent("jarvis");
    let id = t.reserve(&lease, 7, ctx(10)).unwrap();
    assert_eq!(
        t.reserve(&lease, 7, ctx(10)),
        Err(ThrottleError::DuplicateReservation)
    );
    assert_eq!(t.usage().context_tokens, 10);
    // Another agent may use the same request key.
    let other = t.register_agent("other");
    t.reserve(&other, 7, ctx(10)).unwrap();
    t.release(&lease, id).unwrap();
}

#[test]
fn double_and_foreign_release_are_refused() {
    let (t, _) = setup();
    let owner = t.register_agent("owner");
    let other = t.register_agent("other");
    let id = t.reserve(&owner, 1, slots(1)).unwrap();
    assert_eq!(t.release(&other, id), Err(ThrottleError::NotOwner));
    assert_eq!(t.settle(&other, id, 0), Err(ThrottleError::NotOwner));
    t.release(&owner, id).unwrap();
    assert_eq!(t.release(&owner, id), Err(ThrottleError::AlreadyReleased));
    assert_eq!(t.settle(&owner, id, 0), Err(ThrottleError::AlreadyReleased));
    assert_eq!(
        t.release(&owner, ReservationId(999)),
        Err(ThrottleError::UnknownReservation)
    );
    assert_eq!(t.usage().agent_slots, 0);
}

#[test]
fn stale_leases_cannot_reserve_and_terminated_ones_are_reclaimed() {
    let (t, _) = setup();
    let old = t.register_agent("jarvis");
    t.reserve(&old, 1, slots(2)).unwrap();
    t.reserve(&old, 2, spend(400_000)).unwrap();
    let new = t.register_agent("jarvis");
    assert_eq!(t.reserve(&old, 3, slots(1)), Err(ThrottleError::StaleLease));
    // The restarted agent cannot touch the zombie's reservations either.
    assert_eq!(
        t.release(&new, ReservationId(1)),
        Err(ThrottleError::NotOwner)
    );
    // Until reclaimed, the zombie's resources stay accounted.
    assert_eq!(
        t.reserve(&new, 1, slots(3)),
        Err(ThrottleError::AgentSlotsExhausted)
    );
    assert_eq!(
        t.reclaim_terminated(&old),
        Err(ThrottleError::OwnerNotTerminated)
    );
    t.mark_terminated(&old).unwrap();
    let reclaimed = t.reclaim_terminated(&old).unwrap();
    assert_eq!(reclaimed.agent_slots, 2);
    assert_eq!(reclaimed.spend_micros, 400_000);
    let u = t.usage();
    assert_eq!((u.agent_slots, u.reserved_spend_micros), (0, 0));
    assert_eq!(
        u.window_spend_micros, 400_000,
        "reserved spend of a dead agent is charged"
    );
    t.reserve(&new, 1, slots(4)).unwrap();
}

#[test]
fn clock_regression_is_refused() {
    let (t, clock) = setup();
    let lease = t.register_agent("jarvis");
    clock.set_mono(5_000);
    t.reserve(&lease, 1, ctx(1)).unwrap();
    clock.set_mono(4_999);
    assert_eq!(
        t.reserve(&lease, 2, ctx(1)),
        Err(ThrottleError::ClockRegression)
    );
}

#[test]
fn concurrent_admission_never_exceeds_a_limit() {
    let (t, _) = setup();
    let t = Arc::new(t);
    // More attempts than either limit admits: 4 slots, 66 x 3,000 tokens.
    let n = 100;
    let barrier = Arc::new(Barrier::new(n));
    let handles: Vec<_> = (0..n)
        .map(|i| {
            let (t, barrier) = (Arc::clone(&t), Arc::clone(&barrier));
            thread::spawn(move || {
                let lease = t.register_agent(&format!("agent-{i}"));
                barrier.wait();
                let a = t.reserve(&lease, 1, slots(1)).is_ok();
                let b = t.reserve(&lease, 2, ctx(3_000)).is_ok();
                (a, b)
            })
        })
        .collect();
    let results: Vec<(bool, bool)> = handles.into_iter().map(|h| h.join().unwrap()).collect();
    let slot_wins = results.iter().filter(|r| r.0).count();
    let ctx_wins = results.iter().filter(|r| r.1).count() as u64;
    assert_eq!(slot_wins, 4);
    assert_eq!(ctx_wins, 200_000 / 3_000);
    let u = t.usage();
    assert_eq!(u.agent_slots, 4);
    assert_eq!(u.context_tokens, ctx_wins * 3_000);
}
