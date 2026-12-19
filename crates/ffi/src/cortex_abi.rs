//! Cortex over the C ABI: the Human Reconsideration Protocol.
//!
//! ULTRON may challenge an instruction at most three times. Every verified
//! fact must quote a ledger entry verbatim and every inference must cite
//! one; the owner decides; and carrying out a `proceed` still goes through
//! Sentinel with the owner's token. The debate grants no authority.

use std::fmt;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::Mutex;

use serde::Deserialize;
use serde_json::json;
use ultron_kernel::cortex::{
    Concern, CortexError, DebateOutcome, Deliberation, EvidenceLedger, OwnerResponse,
    ProtocolError, SourceKind,
};
use ultron_kernel::keystone::CapabilityToken;
use ultron_kernel::rosetta::Proposal;
use ultron_kernel::sentinel::{ExecutionError, ToolError};

use crate::{
    bytes, classification_json, clear, give, guard, ok_json, parse, text, Reply, UltronKernel,
    ULTRON_DENIED, ULTRON_INTERNAL_ERROR, ULTRON_INVALID_ARGUMENT, ULTRON_OK, ULTRON_TOOL_FAILED,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Record {
    kind: SourceKind,
    content: String,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Carry {
    NotStarted,
    InProgress,
    Done,
}

struct State {
    deliberation: Deliberation,
    ledger: EvidenceLedger,
    outcome: Option<DebateOutcome>,
    carry: Carry,
}

/// One instruction under deliberation, with its evidence ledger.
pub struct UltronDeliberation {
    state: Mutex<State>,
}

impl fmt::Debug for UltronDeliberation {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UltronDeliberation").finish_non_exhaustive()
    }
}

fn protocol_code(e: &ProtocolError) -> &'static str {
    match e {
        ProtocolError::EmptyConcern => "empty_concern",
        ProtocolError::UnknownSource(_) => "unknown_source",
        ProtocolError::QuoteNotInSource(_) => "quote_not_in_source",
        ProtocolError::UnsupportedInference(_) => "unsupported_inference",
        ProtocolError::DebateClosed => "debate_closed",
        ProtocolError::AwaitingOwner => "awaiting_owner",
        ProtocolError::NoOpenChallenge => "no_open_challenge",
    }
}

fn poisoned() -> Reply {
    text(ULTRON_INTERNAL_ERROR, "lock_poisoned")
}

impl UltronKernel {
    /// Starts deliberating on a proposal (`{"proposal_id", "subject",
    /// "tool", "action"}`). Returns the deliberation and a preview:
    /// `{"classification": {...}, "classification_source": "src-1"}`.
    pub fn deliberate(&self, proposal: &[u8]) -> Result<(UltronDeliberation, Vec<u8>), Reply> {
        let Some(p) = parse::<Proposal>(proposal) else {
            return Err(text(ULTRON_INVALID_ARGUMENT, "malformed_proposal"));
        };
        let classification = self.cortex.preview(&p);
        let mut ledger = EvidenceLedger::new();
        let source = ledger.record_classification(&classification);
        let preview = json!({
            "classification": classification_json(&classification),
            "classification_source": source,
        });
        let d = UltronDeliberation {
            state: Mutex::new(State {
                deliberation: self.cortex.deliberate(p),
                ledger,
                outcome: None,
                carry: Carry::NotStarted,
            }),
        };
        Ok((d, preview.to_string().into_bytes()))
    }

    /// Carries out a closed deliberation. `cancel` stops here; `proceed`
    /// goes through Sentinel with `token` exactly like `execute`. A denied
    /// attempt may be retried with another token; a completed one may not.
    pub fn carry_out(&self, d: &UltronDeliberation, token_wire: &[u8], input: &[u8]) -> Reply {
        let (deliberation, outcome) = {
            let Ok(mut st) = d.state.lock() else {
                return poisoned();
            };
            let Some(outcome) = st.outcome.clone() else {
                return text(ULTRON_INVALID_ARGUMENT, "deliberation_open");
            };
            match st.carry {
                Carry::Done => return text(ULTRON_DENIED, "already_carried_out"),
                Carry::InProgress => return text(ULTRON_DENIED, "carry_out_in_progress"),
                Carry::NotStarted => st.carry = Carry::InProgress,
            }
            (st.deliberation.clone(), outcome)
        };
        // The lock is not held while the tool runs, so a tool may use this
        // deliberation (for example, to record its output).
        let token = std::str::from_utf8(token_wire)
            .ok()
            .and_then(|s| CapabilityToken::from_wire(s).ok())
            .map(|t| t.to_bytes())
            .unwrap_or_default();
        let result = self.cortex.carry_out(&deliberation, &outcome, token, input);
        let (ran, reply) = match result {
            Ok(out) => (true, (ULTRON_OK, out)),
            Err(CortexError::CancelledByOwner) => (true, text(ULTRON_DENIED, "cancelled_by_owner")),
            Err(CortexError::Execution(ExecutionError::Denied(r))) => {
                (false, text(ULTRON_DENIED, r.code()))
            }
            Err(CortexError::Execution(ExecutionError::ToolFailed(ToolError(m)))) => {
                (true, text(ULTRON_TOOL_FAILED, m))
            }
            Err(CortexError::Internal(m)) => (false, text(ULTRON_INTERNAL_ERROR, m)),
        };
        let Ok(mut st) = d.state.lock() else {
            return poisoned();
        };
        st.carry = if ran { Carry::Done } else { Carry::NotStarted };
        reply
    }
}

impl UltronDeliberation {
    /// Records evidence the app observed (`tool_output`, `observation` or
    /// `document`): `{"source_id": "src-N"}`. Owner statements enter the
    /// ledger only through `respond`, and classifications only from the
    /// kernel, so neither can be planted here.
    pub fn record(&self, entry: &[u8]) -> Reply {
        let Some(r) = parse::<Record>(entry) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_entry");
        };
        if matches!(
            r.kind,
            SourceKind::OwnerStatement | SourceKind::Classification
        ) {
            return text(ULTRON_INVALID_ARGUMENT, "reserved_source_kind");
        }
        let Ok(mut st) = self.state.lock() else {
            return poisoned();
        };
        let id = st.ledger.record(r.kind, r.content);
        ok_json(json!({ "source_id": id }))
    }

    /// Raises a concern (`{"summary", "evidence": [...]}`). Fabricated or
    /// unsupported evidence is refused. Returns `{"challenge", "text"}`.
    pub fn challenge(&self, concern: &[u8]) -> Reply {
        let Some(c) = parse::<Concern>(concern) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_concern");
        };
        let Ok(mut st) = self.state.lock() else {
            return poisoned();
        };
        let State {
            deliberation,
            ledger,
            ..
        } = &mut *st;
        match deliberation.challenge(&c, ledger) {
            Ok(ch) => ok_json(json!({ "text": ch.render(), "challenge": ch })),
            Err(e) => text(ULTRON_INVALID_ARGUMENT, protocol_code(&e)),
        }
    }

    /// Records the owner's answer (`{"decision": "proceed"|"cancel",
    /// "reason"}`): `{"closed": false, "exchanges": n}` or `{"closed":
    /// true, "outcome": {...}}`.
    pub fn respond(&self, response: &[u8]) -> Reply {
        let Some(r) = parse::<OwnerResponse>(response) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_response");
        };
        let Ok(mut st) = self.state.lock() else {
            return poisoned();
        };
        let State {
            deliberation,
            ledger,
            outcome,
            ..
        } = &mut *st;
        match deliberation.respond(r, ledger) {
            Ok(Some(o)) => {
                let reply = ok_json(json!({ "closed": true, "outcome": &o }));
                *outcome = Some(o);
                reply
            }
            Ok(None) => ok_json(json!({ "closed": false, "exchanges": deliberation.exchanges() })),
            Err(e) => text(ULTRON_INVALID_ARGUMENT, protocol_code(&e)),
        }
    }

    /// ULTRON stops debating and accepts the owner's latest position (or
    /// the instruction as given if it raised no challenge):
    /// `{"outcome": {...}}`.
    pub fn accept(&self) -> Reply {
        let Ok(mut st) = self.state.lock() else {
            return poisoned();
        };
        match st.deliberation.accept() {
            Ok(o) => {
                let reply = ok_json(json!({ "outcome": &o }));
                st.outcome = Some(o);
                reply
            }
            Err(e) => text(ULTRON_INVALID_ARGUMENT, protocol_code(&e)),
        }
    }
}

/// Starts a deliberation. Returns null on failure; `out` receives the
/// preview on success or the reason on failure (free either with
/// `ultron_bytes_free`).
///
/// # Safety
/// `kernel` live; `proposal` valid for `proposal_len` bytes; `out` and
/// `out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_new(
    kernel: *const UltronKernel,
    proposal: *const u8,
    proposal_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> *mut UltronDeliberation {
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return std::ptr::null_mut();
        }
        // SAFETY: caller contract.
        let (Some(k), Some(p)) = (unsafe { kernel.as_ref() }, unsafe {
            bytes(proposal, proposal_len)
        }) else {
            // SAFETY: checked by `clear`.
            unsafe {
                give(
                    out,
                    out_len,
                    text(ULTRON_INVALID_ARGUMENT, "invalid_argument"),
                )
            };
            return std::ptr::null_mut();
        };
        match k.deliberate(p) {
            Ok((d, preview)) => {
                // SAFETY: checked by `clear`.
                unsafe { give(out, out_len, (ULTRON_OK, preview)) };
                Box::into_raw(Box::new(d))
            }
            Err(reply) => {
                // SAFETY: checked by `clear`.
                unsafe { give(out, out_len, reply) };
                std::ptr::null_mut()
            }
        }
    }));
    result.unwrap_or(std::ptr::null_mut())
}

/// Destroys a deliberation. Null is ignored.
///
/// # Safety
/// `deliberation` must be null or a live pointer from
/// `ultron_deliberation_new`, not used concurrently or afterwards.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_free(deliberation: *mut UltronDeliberation) {
    if deliberation.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller contract: a live pointer from `Box::into_raw`.
        drop(unsafe { Box::from_raw(deliberation) });
    }));
}

/// Shared shape of the JSON-in, JSON-out deliberation calls.
///
/// # Safety
/// `d` null or live; `input` valid for `input_len` bytes; `out`/`out_len`
/// null or valid for writes.
unsafe fn json_call(
    d: *const UltronDeliberation,
    input: *const u8,
    input_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
    f: impl FnOnce(&UltronDeliberation, &[u8]) -> Reply,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let (Some(d), Some(i)) = (unsafe { d.as_ref() }, unsafe { bytes(input, input_len) }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, f(d, i)) }
    })
}

/// Records app-observed evidence. See `UltronDeliberation::record`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_record(
    deliberation: *const UltronDeliberation,
    entry: *const u8,
    entry_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            deliberation,
            entry,
            entry_len,
            out,
            out_len,
            UltronDeliberation::record,
        )
    }
}

/// Raises a concern. See `UltronDeliberation::challenge`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_challenge(
    deliberation: *const UltronDeliberation,
    concern: *const u8,
    concern_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            deliberation,
            concern,
            concern_len,
            out,
            out_len,
            UltronDeliberation::challenge,
        )
    }
}

/// Records the owner's answer. See `UltronDeliberation::respond`.
///
/// # Safety
/// See `json_call`.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_respond(
    deliberation: *const UltronDeliberation,
    response: *const u8,
    response_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract.
    unsafe {
        json_call(
            deliberation,
            response,
            response_len,
            out,
            out_len,
            UltronDeliberation::respond,
        )
    }
}

/// ULTRON accepts the owner's position. See `UltronDeliberation::accept`.
///
/// # Safety
/// `deliberation` live; `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_accept(
    deliberation: *const UltronDeliberation,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    // SAFETY: forwarded caller contract; the input is empty.
    unsafe {
        json_call(deliberation, std::ptr::null(), 0, out, out_len, |d, _| {
            d.accept()
        })
    }
}

/// Carries out a closed deliberation through Sentinel with the owner's
/// token (wire form). Codes and `out` as for `ultron_execute`.
///
/// # Safety
/// `kernel` and `deliberation` live; buffers valid for their lengths;
/// `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_deliberation_carry_out(
    kernel: *const UltronKernel,
    deliberation: *const UltronDeliberation,
    token: *const u8,
    token_len: usize,
    input: *const u8,
    input_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let (Some(k), Some(d), Some(t), Some(i)) = (
            unsafe { kernel.as_ref() },
            unsafe { deliberation.as_ref() },
            unsafe { bytes(token, token_len) },
            unsafe { bytes(input, input_len) },
        ) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, k.carry_out(d, t, i)) }
    })
}
