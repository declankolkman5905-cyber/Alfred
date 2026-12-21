//! Throttle over the C ABI: the four hard limits for the app's model calls
//! (context tokens, VRAM, agent slots, rolling spend in micro-dollars).
//!
//! Spend state is in memory by default. An optional private journal keeps
//! the rolling spend window and circuit breaker across process restarts.
//! Leases are handed to callers as numbers; lease values never leave here.

use std::collections::HashMap;
use std::fmt;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use serde::Deserialize;
use serde_json::json;
use ultron_kernel::clock::SystemClock;
use ultron_kernel::throttle::{
    Lease, ReservationId, Resources, Throttle, ThrottleError, ThrottleLimits,
};

use crate::{
    bytes, clear, give, guard, ok_json, parse, text, Reply, MAX_JSON_BYTES, ULTRON_DENIED,
    ULTRON_INTERNAL_ERROR, ULTRON_INVALID_ARGUMENT, ULTRON_LIMIT_EXCEEDED, ULTRON_OK,
};

const MAX_AGENT_LEN: usize = 128;
const NANOS_PER_SEC: u64 = 1_000_000_000;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Limits {
    max_context_tokens: u64,
    max_vram_mb: u64,
    max_agent_slots: u64,
    max_spend_micros: u64,
    spend_window_secs: u64,
    /// Optional absolute path for durable spend and circuit-breaker state.
    #[serde(default)]
    spend_state_path: Option<String>,
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
struct Amounts {
    context_tokens: u64,
    vram_mb: u64,
    agent_slots: u64,
    spend_micros: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reserve {
    lease: u64,
    request_key: u64,
    amounts: Amounts,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Settle {
    lease: u64,
    reservation: u64,
    actual_spend_micros: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Release {
    lease: u64,
    reservation: u64,
}

/// Limit refusals are `ULTRON_LIMIT_EXCEEDED`; protocol misuse (stale or
/// foreign leases, double release, ...) is `ULTRON_DENIED`.
fn refusal(e: ThrottleError) -> Reply {
    let code = match e {
        ThrottleError::ContextTokensExhausted
        | ThrottleError::VramExhausted
        | ThrottleError::AgentSlotsExhausted
        | ThrottleError::SpendExhausted
        | ThrottleError::CircuitOpen => ULTRON_LIMIT_EXCEEDED,
        ThrottleError::StateUnavailable | ThrottleError::SettlementUncertain => {
            ULTRON_INTERNAL_ERROR
        },
        _ => ULTRON_DENIED,
    };
    text(code, e.code())
}

/// A Throttle plus the leases it handed out through the ABI, by number.
pub struct UltronThrottle {
    throttle: Throttle,
    leases: Mutex<HashMap<u64, Lease>>,
    next_lease: AtomicU64,
}

impl fmt::Debug for UltronThrottle {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UltronThrottle").finish_non_exhaustive()
    }
}

impl UltronThrottle {
    /// Builds a Throttle from strict JSON limits.
    pub fn from_limits_json(json: &[u8]) -> Result<Self, String> {
        if json.len() > MAX_JSON_BYTES {
            return Err("limits too large".into());
        }
        let l: Limits = serde_json::from_slice(json).map_err(|e| format!("invalid limits: {e}"))?;
        let window = match l.spend_window_secs.checked_mul(NANOS_PER_SEC) {
            Some(w) if w > 0 => w,
            _ => return Err("spend_window_secs must be at least 1 and fit in nanoseconds".into()),
        };
        let limits = ThrottleLimits {
            max_context_tokens: l.max_context_tokens,
            max_vram_mb: l.max_vram_mb,
            max_agent_slots: l.max_agent_slots,
            max_spend_micros: l.max_spend_micros,
            spend_window_nanos: window,
        };
        let clock = Arc::new(SystemClock::new());
        let throttle = match l.spend_state_path.as_deref() {
            Some(path) => {
                Throttle::with_spend_state(limits, clock.clone(), clock.clone(), Path::new(path))
                    .map_err(|_| {
                        "persistent spend state could not be opened or validated".to_string()
                    })?
            }
            None => Throttle::new(limits, clock),
        };
        Ok(Self {
            throttle,
            leases: Mutex::new(HashMap::new()),
            next_lease: AtomicU64::new(1),
        })
    }

    fn lease(&self, id: u64) -> Result<Lease, Reply> {
        let map = self
            .leases
            .lock()
            .map_err(|_| text(ULTRON_INTERNAL_ERROR, "lock_poisoned"))?;
        map.get(&id)
            .cloned()
            .ok_or_else(|| text(ULTRON_DENIED, "unknown_lease"))
    }

    /// Registers an agent: `{"lease", "agent", "generation"}`. Registering
    /// the same agent again supersedes its earlier lease.
    pub fn register_agent(&self, agent: &[u8]) -> Reply {
        let Ok(agent) = std::str::from_utf8(agent) else {
            return text(ULTRON_INVALID_ARGUMENT, "invalid_agent");
        };
        if agent.is_empty() || agent.len() > MAX_AGENT_LEN || agent.chars().any(char::is_control) {
            return text(ULTRON_INVALID_ARGUMENT, "invalid_agent");
        }
        let Ok(mut map) = self.leases.lock() else {
            return text(ULTRON_INTERNAL_ERROR, "lock_poisoned");
        };
        let lease = self.throttle.register_agent(agent);
        let id = self.next_lease.fetch_add(1, Ordering::Relaxed);
        let reply = ok_json(json!({
            "lease": id, "agent": lease.agent(), "generation": lease.generation()
        }));
        map.insert(id, lease);
        reply
    }

    /// Admits a reservation atomically or changes nothing:
    /// `{"reservation": n}`.
    pub fn reserve(&self, request: &[u8]) -> Reply {
        let Some(r) = parse::<Reserve>(request) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_request");
        };
        let lease = match self.lease(r.lease) {
            Ok(l) => l,
            Err(reply) => return reply,
        };
        let amounts = Resources {
            context_tokens: r.amounts.context_tokens,
            vram_mb: r.amounts.vram_mb,
            agent_slots: r.amounts.agent_slots,
            spend_micros: r.amounts.spend_micros,
        };
        match self.throttle.reserve(&lease, r.request_key, amounts) {
            Ok(ReservationId(id)) => ok_json(json!({ "reservation": id })),
            Err(e) => refusal(e),
        }
    }

    /// Releases a reservation and records what was actually spent:
    /// `{"circuit_open": bool}`. Overspending opens the circuit breaker.
    pub fn settle(&self, request: &[u8]) -> Reply {
        let Some(s) = parse::<Settle>(request) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_request");
        };
        let lease = match self.lease(s.lease) {
            Ok(l) => l,
            Err(reply) => return reply,
        };
        match self
            .throttle
            .settle(&lease, ReservationId(s.reservation), s.actual_spend_micros)
        {
            Ok(()) => ok_json(json!({ "circuit_open": self.throttle.usage().circuit_open })),
            Err(e) => refusal(e),
        }
    }

    /// Releases a reservation without spending.
    pub fn release(&self, request: &[u8]) -> Reply {
        let Some(r) = parse::<Release>(request) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_request");
        };
        let lease = match self.lease(r.lease) {
            Ok(l) => l,
            Err(reply) => return reply,
        };
        match self.throttle.release(&lease, ReservationId(r.reservation)) {
            Ok(()) => (ULTRON_OK, Vec::new()),
            Err(e) => refusal(e),
        }
    }

    /// Supervisor action for an agent task that ended without cleaning up:
    /// retires the lease and frees what it held (returned as JSON).
    pub fn reclaim(&self, lease_id: u64) -> Reply {
        let Ok(mut map) = self.leases.lock() else {
            return text(ULTRON_INTERNAL_ERROR, "lock_poisoned");
        };
        let Some(lease) = map.get(&lease_id).cloned() else {
            return text(ULTRON_DENIED, "unknown_lease");
        };
        if let Err(e) = self.throttle.mark_terminated(&lease) {
            return refusal(e);
        }
        match self.throttle.reclaim_terminated(&lease) {
            Ok(r) => {
                map.remove(&lease_id);
                ok_json(json!({
                    "context_tokens": r.context_tokens, "vram_mb": r.vram_mb,
                    "agent_slots": r.agent_slots, "spend_micros": r.spend_micros
                }))
            }
            Err(e) => refusal(e),
        }
    }

    /// Current accounting.
    pub fn usage(&self) -> Reply {
        let u = self.throttle.usage();
        ok_json(json!({
            "context_tokens": u.context_tokens,
            "vram_mb": u.vram_mb,
            "agent_slots": u.agent_slots,
            "reserved_spend_micros": u.reserved_spend_micros,
            "window_spend_micros": u.window_spend_micros,
            "circuit_open": u.circuit_open,
            "active_reservations": u.active_reservations,
        }))
    }

    /// Owner action: closes the circuit breaker after reviewing an overspend.
    pub fn reset_circuit(&self) -> i32 {
        match self.throttle.reset_circuit() {
            Ok(()) => ULTRON_OK,
            Err(_) => ULTRON_INTERNAL_ERROR,
        }
    }
}

/// Creates a Throttle from JSON limits. Returns null on failure and, if
/// `error_out` is non-null, a message to free with `ultron_bytes_free`.
///
/// # Safety
/// `limits` must be valid for `limits_len` bytes; `error_out`/`error_len`
/// must be null or valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_new(
    limits: *const u8,
    limits_len: usize,
    error_out: *mut *mut u8,
    error_len: *mut usize,
) -> *mut UltronThrottle {
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller contract.
        let has_error_out = unsafe { clear(error_out, error_len) };
        // SAFETY: caller contract.
        let built = match unsafe { bytes(limits, limits_len) } {
            None => Err("limits pointer is null".to_string()),
            Some(l) => UltronThrottle::from_limits_json(l),
        };
        match built {
            Ok(t) => Box::into_raw(Box::new(t)),
            Err(msg) => {
                if has_error_out {
                    // SAFETY: checked by `clear`.
                    unsafe { give(error_out, error_len, text(ULTRON_INVALID_ARGUMENT, msg)) };
                }
                std::ptr::null_mut()
            }
        }
    }));
    result.unwrap_or(std::ptr::null_mut())
}

/// Destroys a Throttle. Null is ignored. No other call may use it
/// concurrently or afterwards.
///
/// # Safety
/// `throttle` must be null or a live pointer from `ultron_throttle_new`.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_free(throttle: *mut UltronThrottle) {
    if throttle.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller contract: a live pointer from `Box::into_raw`.
        drop(unsafe { Box::from_raw(throttle) });
    }));
}

/// Shared shape of the JSON-in, JSON-out Throttle calls.
///
/// # Safety
/// `throttle` null or live; `input` valid for `input_len` bytes; `out` and
/// `out_len` null or valid for writes.
unsafe fn json_call(
    throttle: *const UltronThrottle,
    input: *const u8,
    input_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
    f: impl FnOnce(&UltronThrottle, &[u8]) -> Reply,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let (Some(t), Some(i)) = (unsafe { throttle.as_ref() }, unsafe {
            bytes(input, input_len)
        }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, f(t, i)) }
    })
}

/// Registers an agent (UTF-8 name); `out` receives `{"lease", "agent",
/// "generation"}`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_register_agent(
    throttle: *const UltronThrottle,
    agent: *const u8,
    agent_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            throttle,
            agent,
            agent_len,
            out,
            out_len,
            UltronThrottle::register_agent,
        )
    }
}

/// Reserves resources: `{"lease", "request_key", "amounts": {...}}`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_reserve(
    throttle: *const UltronThrottle,
    request: *const u8,
    request_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            throttle,
            request,
            request_len,
            out,
            out_len,
            UltronThrottle::reserve,
        )
    }
}

/// Settles a reservation: `{"lease", "reservation", "actual_spend_micros"}`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_settle(
    throttle: *const UltronThrottle,
    request: *const u8,
    request_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            throttle,
            request,
            request_len,
            out,
            out_len,
            UltronThrottle::settle,
        )
    }
}

/// Releases a reservation unspent: `{"lease", "reservation"}`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_release(
    throttle: *const UltronThrottle,
    request: *const u8,
    request_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            throttle,
            request,
            request_len,
            out,
            out_len,
            UltronThrottle::release,
        )
    }
}

/// Retires a lease whose task ended and frees what it held.
///
/// # Safety
/// `throttle` live; `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_reclaim(
    throttle: *const UltronThrottle,
    lease: u64,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract; the input is empty.
    unsafe {
        json_call(throttle, std::ptr::null(), 0, out, out_len, |t, _| {
            t.reclaim(lease)
        })
    }
}

/// Current accounting as JSON.
///
/// # Safety
/// `throttle` live; `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_usage(
    throttle: *const UltronThrottle,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract; the input is empty.
    unsafe {
        json_call(throttle, std::ptr::null(), 0, out, out_len, |t, _| {
            t.usage()
        })
    }
}

/// Owner action: closes the circuit breaker.
///
/// # Safety
/// `throttle` must be live.
#[no_mangle]
pub unsafe extern "C" fn ultron_throttle_reset_circuit(throttle: *const UltronThrottle) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        let Some(t) = (unsafe { throttle.as_ref() }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        t.reset_circuit()
    })
}
