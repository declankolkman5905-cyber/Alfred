//! Throttle — the compute and context resource governor.
//!
//! Four hard limits, all integers:
//!
//! 1. active LLM context tokens;
//! 2. GPU VRAM reservations, in MB (on iPhone: unified memory set aside for
//!    an on-device model);
//! 3. concurrent Jarvis agent slots;
//! 4. API spend over a rolling window, in micro-dollars (1 USD = 1,000,000).
//!
//! # Guarantees
//!
//! * **Atomic, all-or-nothing admission.** One mutex guards all state; a
//!   reservation either fits every limit and is recorded in full, or nothing
//!   changes.
//! * **Overflow rejection.** Every sum uses checked arithmetic.
//! * **Ownership.** Each reservation belongs to a [`Lease`] (agent +
//!   generation). Only that lease can release it.
//! * **No duplicates, no double release.** A lease cannot hold two
//!   reservations under the same request key; releasing twice is an error.
//! * **Spend is reserved up front** so concurrent calls cannot jointly
//!   overspend, then settled with the actual cost. Settling above the
//!   reservation trips a circuit breaker immediately; while it is open, no
//!   spend-bearing reservation is admitted until the owner resets it.
//! * **Clock regression fails closed.** If the injected monotonic clock goes
//!   backwards, admissions are refused until it catches up.
//! * **Crashes do not leak resources, and nothing is recovered silently.**
//!   A crashed agent's reservations are reclaimed only through
//!   [`Throttle::reclaim_terminated`], which requires the exact lease and a
//!   prior [`Throttle::mark_terminated`] by the supervisor that observed the
//!   exit. Reclaimed spend reservations are charged as spent, because the
//!   calls may have happened.

use crate::clock::MonotonicClock;
use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::sync::{Arc, Mutex, MutexGuard};

/// The four hard limits.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ThrottleLimits {
    /// Maximum active LLM context tokens.
    pub max_context_tokens: u64,
    /// Maximum reserved VRAM, MB.
    pub max_vram_mb: u64,
    /// Maximum concurrent agent slots.
    pub max_agent_slots: u64,
    /// Maximum spend per rolling window, micro-dollars.
    pub max_spend_micros: u64,
    /// Rolling window length, nanoseconds.
    pub spend_window_nanos: u64,
}

/// An amount of each resource.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Resources {
    /// LLM context tokens.
    pub context_tokens: u64,
    /// VRAM, MB.
    pub vram_mb: u64,
    /// Agent slots.
    pub agent_slots: u64,
    /// Estimated (reserved) spend, micro-dollars.
    pub spend_micros: u64,
}

/// An agent's identity for resource ownership: the agent id plus the
/// generation issued when it registered. A restarted agent gets a new
/// generation, so a zombie process holding an old lease cannot act.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Lease {
    agent: String,
    generation: u64,
}

impl Lease {
    /// Agent id.
    pub fn agent(&self) -> &str {
        &self.agent
    }
    /// Generation number.
    pub fn generation(&self) -> u64 {
        self.generation
    }
}

/// Identifies a reservation.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ReservationId(pub u64);

/// Why the Throttle refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ThrottleError {
    /// Context tokens would exceed the limit.
    ContextTokensExhausted,
    /// VRAM would exceed the limit.
    VramExhausted,
    /// Agent slots would exceed the limit.
    AgentSlotsExhausted,
    /// Spend in the window would exceed the limit.
    SpendExhausted,
    /// The overspend circuit breaker is open.
    CircuitOpen,
    /// A sum overflowed.
    Overflow,
    /// The lease already holds a reservation with this request key.
    DuplicateReservation,
    /// The reservation was already released.
    AlreadyReleased,
    /// No such reservation was ever issued.
    UnknownReservation,
    /// The reservation belongs to another lease.
    NotOwner,
    /// The lease is not current (re-registered or terminated).
    StaleLease,
    /// The lease was never issued.
    UnknownLease,
    /// Reclaiming requires the lease to be marked terminated first.
    OwnerNotTerminated,
    /// The monotonic clock went backwards.
    ClockRegression,
    /// An empty reservation was requested.
    EmptyReservation,
}

impl ThrottleError {
    /// Stable machine-readable code.
    pub fn code(self) -> &'static str {
        match self {
            ThrottleError::ContextTokensExhausted => "context_tokens_exhausted",
            ThrottleError::VramExhausted => "vram_exhausted",
            ThrottleError::AgentSlotsExhausted => "agent_slots_exhausted",
            ThrottleError::SpendExhausted => "spend_exhausted",
            ThrottleError::CircuitOpen => "circuit_open",
            ThrottleError::Overflow => "overflow",
            ThrottleError::DuplicateReservation => "duplicate_reservation",
            ThrottleError::AlreadyReleased => "already_released",
            ThrottleError::UnknownReservation => "unknown_reservation",
            ThrottleError::NotOwner => "not_owner",
            ThrottleError::StaleLease => "stale_lease",
            ThrottleError::UnknownLease => "unknown_lease",
            ThrottleError::OwnerNotTerminated => "owner_not_terminated",
            ThrottleError::ClockRegression => "clock_regression",
            ThrottleError::EmptyReservation => "empty_reservation",
        }
    }
}

impl fmt::Display for ThrottleError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.code())
    }
}

impl std::error::Error for ThrottleError {}

/// Current accounting.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Usage {
    /// Reserved context tokens.
    pub context_tokens: u64,
    /// Reserved VRAM, MB.
    pub vram_mb: u64,
    /// Occupied agent slots.
    pub agent_slots: u64,
    /// Spend reserved but not yet settled.
    pub reserved_spend_micros: u64,
    /// Settled spend inside the current window.
    pub window_spend_micros: u64,
    /// Whether the overspend breaker is open.
    pub circuit_open: bool,
    /// Number of active reservations.
    pub active_reservations: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum LeaseState {
    Current,
    Superseded,
    Terminated,
}

struct Reservation {
    lease: Lease,
    request_key: u64,
    amounts: Resources,
}

struct State {
    usage: Resources,
    reservations: HashMap<ReservationId, Reservation>,
    keys: HashMap<(Lease, u64), ReservationId>,
    leases: HashMap<Lease, LeaseState>,
    generations: HashMap<String, u64>,
    next_id: u64,
    spend_events: VecDeque<(u64, u64)>,
    last_now: u64,
    circuit_open: bool,
}

/// The resource governor.
pub struct Throttle {
    limits: ThrottleLimits,
    clock: Arc<dyn MonotonicClock>,
    state: Mutex<State>,
}

impl fmt::Debug for Throttle {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Throttle")
            .field("limits", &self.limits)
            .finish_non_exhaustive()
    }
}

impl Throttle {
    /// Creates a governor with the given limits and clock.
    pub fn new(limits: ThrottleLimits, clock: Arc<dyn MonotonicClock>) -> Self {
        let now = clock.now_nanos();
        Self {
            limits,
            clock,
            state: Mutex::new(State {
                usage: Resources::default(),
                reservations: HashMap::new(),
                keys: HashMap::new(),
                leases: HashMap::new(),
                generations: HashMap::new(),
                next_id: 1,
                spend_events: VecDeque::new(),
                last_now: now,
                circuit_open: false,
            }),
        }
    }

    /// The configured limits.
    pub fn limits(&self) -> ThrottleLimits {
        self.limits
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        // The state is updated only after every check passes, so a panic
        // while holding the lock cannot leave a half-applied reservation.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Reads the clock, refusing if it moved backwards.
    fn now(&self, st: &mut State) -> Result<u64, ThrottleError> {
        let now = self.clock.now_nanos();
        if now < st.last_now {
            return Err(ThrottleError::ClockRegression);
        }
        st.last_now = now;
        Ok(now)
    }

    fn prune(&self, st: &mut State, now: u64) {
        // An event at time t counts while now - t < window.
        while let Some(&(t, _)) = st.spend_events.front() {
            if now.saturating_sub(t) >= self.limits.spend_window_nanos {
                st.spend_events.pop_front();
            } else {
                break;
            }
        }
    }

    fn window_spend(st: &State) -> u128 {
        st.spend_events.iter().map(|&(_, m)| u128::from(m)).sum()
    }

    /// Registers (or re-registers) an agent and returns its new lease. Any
    /// earlier lease of the same agent becomes stale; its reservations stay
    /// accounted until the supervisor reclaims them.
    pub fn register_agent(&self, agent: &str) -> Lease {
        let mut st = self.lock();
        let gen = st.generations.entry(agent.to_owned()).or_insert(0);
        *gen += 1;
        let lease = Lease {
            agent: agent.to_owned(),
            generation: *gen,
        };
        let stale: Vec<Lease> = st
            .leases
            .iter()
            .filter(|(l, s)| l.agent == agent && **s == LeaseState::Current)
            .map(|(l, _)| l.clone())
            .collect();
        for l in stale {
            st.leases.insert(l, LeaseState::Superseded);
        }
        st.leases.insert(lease.clone(), LeaseState::Current);
        lease
    }

    /// Admits a reservation atomically, or changes nothing.
    pub fn reserve(
        &self,
        lease: &Lease,
        request_key: u64,
        amounts: Resources,
    ) -> Result<ReservationId, ThrottleError> {
        if amounts == Resources::default() {
            return Err(ThrottleError::EmptyReservation);
        }
        let mut st = self.lock();
        match st.leases.get(lease) {
            Some(LeaseState::Current) => {}
            Some(_) => return Err(ThrottleError::StaleLease),
            None => return Err(ThrottleError::UnknownLease),
        }
        if st.keys.contains_key(&(lease.clone(), request_key)) {
            return Err(ThrottleError::DuplicateReservation);
        }
        let now = self.now(&mut st)?;
        self.prune(&mut st, now);
        if amounts.spend_micros > 0 && st.circuit_open {
            return Err(ThrottleError::CircuitOpen);
        }
        let u = st.usage;
        let ctx = u
            .context_tokens
            .checked_add(amounts.context_tokens)
            .ok_or(ThrottleError::Overflow)?;
        let vram = u
            .vram_mb
            .checked_add(amounts.vram_mb)
            .ok_or(ThrottleError::Overflow)?;
        let slots = u
            .agent_slots
            .checked_add(amounts.agent_slots)
            .ok_or(ThrottleError::Overflow)?;
        let reserved = u
            .spend_micros
            .checked_add(amounts.spend_micros)
            .ok_or(ThrottleError::Overflow)?;
        if ctx > self.limits.max_context_tokens {
            return Err(ThrottleError::ContextTokensExhausted);
        }
        if vram > self.limits.max_vram_mb {
            return Err(ThrottleError::VramExhausted);
        }
        if slots > self.limits.max_agent_slots {
            return Err(ThrottleError::AgentSlotsExhausted);
        }
        if amounts.spend_micros > 0
            && Self::window_spend(&st) + u128::from(reserved)
                > u128::from(self.limits.max_spend_micros)
        {
            return Err(ThrottleError::SpendExhausted);
        }
        let id = ReservationId(st.next_id);
        st.next_id = st.next_id.checked_add(1).ok_or(ThrottleError::Overflow)?;
        // Every check passed: apply the whole reservation at once.
        st.usage = Resources {
            context_tokens: ctx,
            vram_mb: vram,
            agent_slots: slots,
            spend_micros: reserved,
        };
        st.keys.insert((lease.clone(), request_key), id);
        st.reservations.insert(
            id,
            Reservation {
                lease: lease.clone(),
                request_key,
                amounts,
            },
        );
        Ok(id)
    }

    fn take(
        &self,
        st: &mut State,
        lease: &Lease,
        id: ReservationId,
    ) -> Result<Reservation, ThrottleError> {
        match st.reservations.get(&id) {
            None if id.0 < st.next_id && id.0 > 0 => return Err(ThrottleError::AlreadyReleased),
            None => return Err(ThrottleError::UnknownReservation),
            Some(r) if &r.lease != lease => return Err(ThrottleError::NotOwner),
            Some(_) => {}
        }
        let r = st
            .reservations
            .remove(&id)
            .ok_or(ThrottleError::UnknownReservation)?;
        st.keys.remove(&(r.lease.clone(), r.request_key));
        let u = &mut st.usage;
        // These cannot underflow: usage is the sum of active reservations.
        u.context_tokens -= r.amounts.context_tokens;
        u.vram_mb -= r.amounts.vram_mb;
        u.agent_slots -= r.amounts.agent_slots;
        u.spend_micros -= r.amounts.spend_micros;
        Ok(r)
    }

    /// Releases a reservation without spending (the work did not happen).
    pub fn release(&self, lease: &Lease, id: ReservationId) -> Result<(), ThrottleError> {
        let mut st = self.lock();
        self.take(&mut st, lease, id).map(|_| ())
    }

    /// Releases a reservation and records the actual spend. If the actual
    /// spend exceeds the reservation, or pushes the window over the limit,
    /// the circuit breaker opens immediately. The spend is recorded either
    /// way, because it already happened.
    pub fn settle(
        &self,
        lease: &Lease,
        id: ReservationId,
        actual_spend_micros: u64,
    ) -> Result<(), ThrottleError> {
        let mut st = self.lock();
        // Record at the latest time seen if the clock regressed: keeping the
        // event in the window longer is the conservative choice.
        let now = self.clock.now_nanos().max(st.last_now);
        st.last_now = now;
        let r = self.take(&mut st, lease, id)?;
        if actual_spend_micros > 0 {
            st.spend_events.push_back((now, actual_spend_micros));
        }
        self.prune(&mut st, now);
        let over_reservation = actual_spend_micros > r.amounts.spend_micros;
        let over_window = Self::window_spend(&st) > u128::from(self.limits.max_spend_micros);
        if over_reservation || over_window {
            st.circuit_open = true;
        }
        Ok(())
    }

    /// Owner action: closes the circuit breaker after reviewing an overspend.
    pub fn reset_circuit(&self) {
        self.lock().circuit_open = false;
    }

    /// Supervisor action: records that the process holding `lease` has
    /// exited. Only the supervisor that observed the exit should call this.
    pub fn mark_terminated(&self, lease: &Lease) -> Result<(), ThrottleError> {
        let mut st = self.lock();
        match st.leases.get_mut(lease) {
            Some(s) => {
                *s = LeaseState::Terminated;
                Ok(())
            }
            None => Err(ThrottleError::UnknownLease),
        }
    }

    /// Reclaims every reservation of a terminated lease. Spend reservations
    /// are charged as spent. Returns the amounts reclaimed.
    pub fn reclaim_terminated(&self, lease: &Lease) -> Result<Resources, ThrottleError> {
        let mut st = self.lock();
        match st.leases.get(lease) {
            Some(LeaseState::Terminated) => {}
            Some(_) => return Err(ThrottleError::OwnerNotTerminated),
            None => return Err(ThrottleError::UnknownLease),
        }
        let now = self.clock.now_nanos().max(st.last_now);
        st.last_now = now;
        let mut ids: Vec<ReservationId> = st
            .reservations
            .iter()
            .filter(|(_, r)| &r.lease == lease)
            .map(|(id, _)| *id)
            .collect();
        ids.sort();
        let mut total = Resources::default();
        for id in ids {
            let r = self.take(&mut st, lease, id)?;
            total.context_tokens = total
                .context_tokens
                .saturating_add(r.amounts.context_tokens);
            total.vram_mb = total.vram_mb.saturating_add(r.amounts.vram_mb);
            total.agent_slots = total.agent_slots.saturating_add(r.amounts.agent_slots);
            total.spend_micros = total.spend_micros.saturating_add(r.amounts.spend_micros);
            if r.amounts.spend_micros > 0 {
                st.spend_events.push_back((now, r.amounts.spend_micros));
            }
        }
        Ok(total)
    }

    /// A snapshot of current accounting.
    pub fn usage(&self) -> Usage {
        let mut st = self.lock();
        let now = self.clock.now_nanos().max(st.last_now);
        self.prune(&mut st, now);
        Usage {
            context_tokens: st.usage.context_tokens,
            vram_mb: st.usage.vram_mb,
            agent_slots: st.usage.agent_slots,
            reserved_spend_micros: st.usage.spend_micros,
            window_spend_micros: u64::try_from(Self::window_spend(&st)).unwrap_or(u64::MAX),
            circuit_open: st.circuit_open,
            active_reservations: st.reservations.len(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clock::ManualClock;

    fn limits() -> ThrottleLimits {
        ThrottleLimits {
            max_context_tokens: 1_000,
            max_vram_mb: 4_096,
            max_agent_slots: 2,
            max_spend_micros: 1_000_000,
            spend_window_nanos: 1_000,
        }
    }

    #[test]
    fn reserve_and_release_restore_usage() {
        let clock = ManualClock::new(0, 0);
        let t = Throttle::new(limits(), Arc::new(clock));
        let l = t.register_agent("jarvis");
        let id = t
            .reserve(
                &l,
                1,
                Resources {
                    context_tokens: 100,
                    vram_mb: 10,
                    agent_slots: 1,
                    spend_micros: 5,
                },
            )
            .unwrap();
        assert_eq!(t.usage().context_tokens, 100);
        t.release(&l, id).unwrap();
        assert_eq!(t.usage(), Usage::default());
    }
}
