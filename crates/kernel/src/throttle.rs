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

use crate::clock::{MonotonicClock, WallClock};
use crate::spend_store::SpendStore;
use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::path::Path;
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
    /// Durable spend state could not be read or committed; spending is denied.
    StateUnavailable,
    /// The provider call may have happened; this reservation must not be refunded.
    SettlementUncertain,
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
            ThrottleError::StateUnavailable => "spend_state_unavailable",
            ThrottleError::SettlementUncertain => "settlement_uncertain",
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

#[derive(Clone)]
struct Reservation {
    lease: Lease,
    request_key: u64,
    amounts: Resources,
    settlement_uncertain: bool,
}

struct SpendPersistChange<'a> {
    next_id: u64,
    pending_add: Option<(u64, u64)>,
    pending_remove: &'a [u64],
    extra_spend: &'a [u64],
    circuit_open: bool,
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
    wall_clock: Option<Arc<dyn WallClock>>,
    spend_store: Option<SpendStore>,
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
            wall_clock: None,
            spend_store: None,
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

    /// Creates a Throttle whose spend ledger survives app and kernel restarts.
    ///
    /// One live Throttle instance may own a given path at a time. On restart,
    /// existing spend is conservatively held for a full window, and any
    /// in-flight spend reservation is charged and opens the circuit breaker
    /// for owner review.
    pub fn with_spend_state(
        limits: ThrottleLimits,
        clock: Arc<dyn MonotonicClock>,
        wall_clock: Arc<dyn WallClock>,
        path: &Path,
    ) -> std::io::Result<Self> {
        let wall_now = wall_clock
            .unix_seconds()
            .ok_or_else(|| std::io::Error::other("wall clock unavailable for spend state"))?;
        let (spend_store, snapshot) = SpendStore::open(path, wall_now, limits.max_spend_micros)?;
        let now = clock.now_nanos();
        let spend_events = snapshot
            .events
            .iter()
            .map(|(_, amount)| (now, *amount))
            .collect();
        Ok(Self {
            limits,
            clock,
            wall_clock: Some(wall_clock),
            spend_store: Some(spend_store),
            state: Mutex::new(State {
                usage: Resources::default(),
                reservations: HashMap::new(),
                keys: HashMap::new(),
                leases: HashMap::new(),
                generations: HashMap::new(),
                next_id: snapshot.next_reservation_id,
                spend_events,
                last_now: now,
                circuit_open: snapshot.circuit_open,
            }),
        })
    }

    /// Writes the current rolling-window events and pending reservations to
    /// the spend journal before the corresponding in-memory change is made.
    fn persist_spend_state(
        &self,
        st: &State,
        now_mono: u64,
        change: SpendPersistChange<'_>,
    ) -> Result<(), ThrottleError> {
        let (Some(store), Some(wall_clock)) = (&self.spend_store, &self.wall_clock) else {
            return Ok(());
        };
        let mut snapshot = store
            .snapshot()
            .map_err(|_| ThrottleError::StateUnavailable)?;
        let wall_now = wall_clock
            .unix_seconds()
            .ok_or(ThrottleError::StateUnavailable)?;
        let effective_wall = wall_now.max(snapshot.high_water_secs);

        let mut events = VecDeque::with_capacity(st.spend_events.len() + change.extra_spend.len());
        for (event_mono, amount) in &st.spend_events {
            let age_secs = now_mono.saturating_sub(*event_mono) / 1_000_000_000;
            events.push_back((effective_wall.saturating_sub(age_secs), *amount));
        }
        for amount in change.extra_spend {
            if *amount > 0 {
                events.push_back((effective_wall, *amount));
            }
        }

        let mut pending: HashMap<u64, u64> = st
            .reservations
            .iter()
            .map(|(id, reservation)| (id.0, reservation.amounts.spend_micros))
            .collect();
        for id in change.pending_remove {
            pending.remove(id);
        }
        if let Some((id, amount)) = change.pending_add {
            pending.insert(id, amount);
        }

        snapshot.high_water_secs = effective_wall;
        snapshot.next_reservation_id = change.next_id;
        snapshot.circuit_open = change.circuit_open;
        snapshot.events = events;
        snapshot.pending = pending;
        store
            .commit(snapshot)
            .map_err(|_| ThrottleError::StateUnavailable)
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
        let next_id = st.next_id.checked_add(1).ok_or(ThrottleError::Overflow)?;
        // Persist the pending reservation before permitting the caller to
        // make a potentially billable provider request.
        if let Err(error) = self.persist_spend_state(
            &st,
            now,
            SpendPersistChange {
                next_id,
                pending_add: Some((id.0, amounts.spend_micros)),
                pending_remove: &[],
                extra_spend: &[],
                circuit_open: st.circuit_open,
            },
        ) {
            st.circuit_open = true;
            return Err(error);
        }
        st.next_id = next_id;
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
                settlement_uncertain: false,
            },
        );
        Ok(id)
    }

    fn reservation(
        &self,
        st: &State,
        lease: &Lease,
        id: ReservationId,
    ) -> Result<Reservation, ThrottleError> {
        match st.reservations.get(&id) {
            None if id.0 < st.next_id && id.0 > 0 => Err(ThrottleError::AlreadyReleased),
            None => Err(ThrottleError::UnknownReservation),
            Some(r) if &r.lease != lease => Err(ThrottleError::NotOwner),
            Some(r) => Ok(r.clone()),
        }
    }

    fn take(
        &self,
        st: &mut State,
        lease: &Lease,
        id: ReservationId,
    ) -> Result<Reservation, ThrottleError> {
        let reservation = self.reservation(st, lease, id)?;
        let r = st
            .reservations
            .remove(&id)
            .ok_or(ThrottleError::UnknownReservation)?;
        debug_assert_eq!(r.request_key, reservation.request_key);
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
        let reservation = self.reservation(&st, lease, id)?;
        if reservation.settlement_uncertain {
            return Err(ThrottleError::SettlementUncertain);
        }
        if let Err(error) = self.persist_spend_state(
            &st,
            st.last_now,
            SpendPersistChange {
                next_id: st.next_id,
                pending_add: None,
                pending_remove: &[id.0],
                extra_spend: &[],
                circuit_open: st.circuit_open,
            },
        ) {
            st.circuit_open = true;
            return Err(error);
        }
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
        let reservation = self.reservation(&st, lease, id)?;
        self.prune(&mut st, now);
        let over_reservation = actual_spend_micros > reservation.amounts.spend_micros;
        let over_window = Self::window_spend(&st) + u128::from(actual_spend_micros)
            > u128::from(self.limits.max_spend_micros);
        let circuit_open = st.circuit_open || over_reservation || over_window;
        let extra_spend = if actual_spend_micros > 0 {
            vec![actual_spend_micros]
        } else {
            Vec::new()
        };
        if let Err(error) = self.persist_spend_state(
            &st,
            now,
            SpendPersistChange {
                next_id: st.next_id,
                pending_add: None,
                pending_remove: &[id.0],
                extra_spend: &extra_spend,
                circuit_open,
            },
        ) {
            // The durable pending reservation is deliberately retained. On
            // restart it will be charged and force owner review. Do not let a
            // generic release path refund an ambiguous provider operation.
            st.circuit_open = true;
            if let Some(pending) = st.reservations.get_mut(&id) {
                pending.settlement_uncertain = true;
            }
            return Err(error);
        }
        self.take(&mut st, lease, id)?;
        if actual_spend_micros > 0 {
            st.spend_events.push_back((now, actual_spend_micros));
        }
        self.prune(&mut st, now);
        st.circuit_open = circuit_open;
        Ok(())
    }

    /// Owner action: closes the circuit breaker after reviewing an overspend.
    pub fn reset_circuit(&self) -> Result<(), ThrottleError> {
        let mut st = self.lock();
        let now = self.clock.now_nanos().max(st.last_now);
        if let Err(error) = self.persist_spend_state(
            &st,
            now,
            SpendPersistChange {
                next_id: st.next_id,
                pending_add: None,
                pending_remove: &[],
                extra_spend: &[],
                circuit_open: false,
            },
        ) {
            st.circuit_open = true;
            return Err(error);
        }
        st.circuit_open = false;
        Ok(())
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
        self.prune(&mut st, now);
        let mut spend_to_charge = Vec::with_capacity(ids.len());
        for id in &ids {
            let reservation = st
                .reservations
                .get(id)
                .ok_or(ThrottleError::UnknownReservation)?;
            if reservation.amounts.spend_micros > 0 {
                spend_to_charge.push(reservation.amounts.spend_micros);
            }
        }
        let reclaim_spend: u128 = spend_to_charge
            .iter()
            .map(|amount| u128::from(*amount))
            .sum();
        let circuit_open = st.circuit_open
            || Self::window_spend(&st) + reclaim_spend > u128::from(self.limits.max_spend_micros);
        let remove_ids: Vec<u64> = ids.iter().map(|id| id.0).collect();
        if let Err(error) = self.persist_spend_state(
            &st,
            now,
            SpendPersistChange {
                next_id: st.next_id,
                pending_add: None,
                pending_remove: &remove_ids,
                extra_spend: &spend_to_charge,
                circuit_open,
            },
        ) {
            st.circuit_open = true;
            return Err(error);
        }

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
        st.circuit_open = circuit_open;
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
    use std::path::PathBuf;

    fn limits() -> ThrottleLimits {
        ThrottleLimits {
            max_context_tokens: 1_000,
            max_vram_mb: 4_096,
            max_agent_slots: 2,
            max_spend_micros: 1_000_000,
            spend_window_nanos: 1_000,
        }
    }

    fn private_spend_path(dir: &tempfile::TempDir) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let root = dir.path().canonicalize().unwrap();
        std::fs::set_permissions(&root, std::fs::Permissions::from_mode(0o700)).unwrap();
        root.join("spend-state.bin")
    }

    #[test]
    fn durable_spend_survives_restart_and_forward_clock_jumps() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_spend_path(&dir);
        let clock = ManualClock::new(1_000, 0);
        {
            let t = Throttle::with_spend_state(
                limits(),
                Arc::new(clock.clone()),
                Arc::new(clock.clone()),
                &path,
            )
            .unwrap();
            let lease = t.register_agent("jarvis");
            let reservation = t
                .reserve(
                    &lease,
                    1,
                    Resources {
                        spend_micros: 300_000,
                        ..Resources::default()
                    },
                )
                .unwrap();
            t.settle(&lease, reservation, 250_000).unwrap();
        }

        // A wall-clock jump must not erase the previous spend window.
        clock.set_wall(9_000_000);
        let reopened = Throttle::with_spend_state(
            limits(),
            Arc::new(clock.clone()),
            Arc::new(clock.clone()),
            &path,
        )
        .unwrap();
        assert_eq!(reopened.usage().window_spend_micros, 250_000);
        let lease = reopened.register_agent("jarvis");
        assert_eq!(
            reopened.reserve(
                &lease,
                2,
                Resources {
                    spend_micros: 800_000,
                    ..Resources::default()
                }
            ),
            Err(ThrottleError::SpendExhausted)
        );
    }

    #[test]
    fn interrupted_spend_reservation_is_charged_and_opens_breaker() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_spend_path(&dir);
        let clock = ManualClock::new(1_000, 0);
        {
            let t = Throttle::with_spend_state(
                limits(),
                Arc::new(clock.clone()),
                Arc::new(clock.clone()),
                &path,
            )
            .unwrap();
            let lease = t.register_agent("jarvis");
            t.reserve(
                &lease,
                1,
                Resources {
                    spend_micros: 400_000,
                    ..Resources::default()
                },
            )
            .unwrap();
            // Simulate an app crash before settle or release.
        }

        let reopened = Throttle::with_spend_state(
            limits(),
            Arc::new(clock.clone()),
            Arc::new(clock.clone()),
            &path,
        )
        .unwrap();
        let usage = reopened.usage();
        assert_eq!(usage.window_spend_micros, 400_000);
        assert!(usage.circuit_open);
        let lease = reopened.register_agent("jarvis");
        assert_eq!(
            reopened.reserve(
                &lease,
                2,
                Resources {
                    spend_micros: 1,
                    ..Resources::default()
                }
            ),
            Err(ThrottleError::CircuitOpen)
        );
    }

    #[test]
    fn durable_circuit_reset_survives_restart_after_owner_review() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_spend_path(&dir);
        let clock = ManualClock::new(1_000, 0);
        {
            let t = Throttle::with_spend_state(
                limits(),
                Arc::new(clock.clone()),
                Arc::new(clock.clone()),
                &path,
            )
            .unwrap();
            let lease = t.register_agent("jarvis");
            let reservation = t
                .reserve(
                    &lease,
                    1,
                    Resources {
                        spend_micros: 100_000,
                        ..Resources::default()
                    },
                )
                .unwrap();
            t.settle(&lease, reservation, 200_000).unwrap();
            assert!(t.usage().circuit_open);
            t.reset_circuit().unwrap();
            assert!(!t.usage().circuit_open);
        }

        let reopened = Throttle::with_spend_state(
            limits(),
            Arc::new(clock.clone()),
            Arc::new(clock.clone()),
            &path,
        )
        .unwrap();
        assert!(!reopened.usage().circuit_open);
        assert_eq!(reopened.usage().window_spend_micros, 200_000);
    }

    #[test]
    fn uncertain_settlement_cannot_be_released_as_a_refund() {
        use std::fs;

        let dir = tempfile::tempdir().unwrap();
        let path = private_spend_path(&dir);
        let clock = ManualClock::new(1_000, 0);
        let t =
            Throttle::with_spend_state(limits(), Arc::new(clock.clone()), Arc::new(clock), &path)
                .unwrap();
        let lease = t.register_agent("jarvis");
        let reservation = t
            .reserve(
                &lease,
                1,
                Resources {
                    spend_micros: 200_000,
                    ..Resources::default()
                },
            )
            .unwrap();
        let original_journal = fs::read(&path).unwrap();

        // Simulate a journal entry that cannot be atomically replaced after
        // the external request may already have been billed.
        fs::remove_file(&path).unwrap();
        fs::create_dir(&path).unwrap();
        assert_eq!(
            t.settle(&lease, reservation, 150_000),
            Err(ThrottleError::StateUnavailable)
        );
        assert_eq!(
            t.release(&lease, reservation),
            Err(ThrottleError::SettlementUncertain)
        );

        fs::remove_dir(&path).unwrap();
        fs::write(&path, original_journal).unwrap();
        fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o600))
            .unwrap();
        t.settle(&lease, reservation, 150_000).unwrap();
        let usage = t.usage();
        assert_eq!(usage.window_spend_micros, 150_000);
        assert!(usage.circuit_open);
    }

    #[test]
    fn durable_reservation_identifiers_are_not_reused_after_restart() {
        let dir = tempfile::tempdir().unwrap();
        let path = private_spend_path(&dir);
        let clock = ManualClock::new(1_000, 0);
        let first_id;
        {
            let t = Throttle::with_spend_state(
                limits(),
                Arc::new(clock.clone()),
                Arc::new(clock.clone()),
                &path,
            )
            .unwrap();
            let lease = t.register_agent("jarvis");
            first_id = t
                .reserve(
                    &lease,
                    1,
                    Resources {
                        context_tokens: 1,
                        ..Resources::default()
                    },
                )
                .unwrap();
            t.release(&lease, first_id).unwrap();
        }
        let reopened = Throttle::with_spend_state(
            limits(),
            Arc::new(clock.clone()),
            Arc::new(clock.clone()),
            &path,
        )
        .unwrap();
        let lease = reopened.register_agent("jarvis");
        let second_id = reopened
            .reserve(
                &lease,
                2,
                Resources {
                    context_tokens: 1,
                    ..Resources::default()
                },
            )
            .unwrap();
        assert!(second_id.0 > first_id.0);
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
