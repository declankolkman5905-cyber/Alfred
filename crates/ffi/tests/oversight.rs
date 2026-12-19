//! Throttle and Cortex through the FFI crate: spend caps and the circuit
//! breaker, lease hygiene, and the reconsideration protocol end to end
//! (evidence checks, the three-exchange limit, cancel, and Sentinel still
//! deciding after the owner says "proceed").

use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use ultron_ffi::*;

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs()
}

fn json_of(reply: &Reply) -> Value {
    serde_json::from_slice(&reply.1).expect("reply is JSON")
}

fn code_text(reply: &Reply) -> (i32, String) {
    (reply.0, String::from_utf8_lossy(&reply.1).into_owned())
}

// ---------------------------------------------------------------- Throttle

fn throttle(max_spend: u64) -> UltronThrottle {
    UltronThrottle::from_limits_json(
        json!({
            "max_context_tokens": 10_000, "max_vram_mb": 0, "max_agent_slots": 2,
            "max_spend_micros": max_spend, "spend_window_secs": 3600
        })
        .to_string()
        .as_bytes(),
    )
    .expect("valid limits")
}

fn lease_of(t: &UltronThrottle, agent: &str) -> u64 {
    let r = t.register_agent(agent.as_bytes());
    assert_eq!(r.0, ULTRON_OK);
    json_of(&r)["lease"].as_u64().unwrap()
}

fn reserve(t: &UltronThrottle, lease: u64, key: u64, spend: u64) -> Reply {
    t.reserve(
        json!({"lease": lease, "request_key": key, "amounts": {"context_tokens": 100, "spend_micros": spend}})
            .to_string()
            .as_bytes(),
    )
}

#[test]
fn spend_cap_is_hard_and_atomic() {
    let t = throttle(1_000);
    let l = lease_of(&t, "jarvis");
    let first = reserve(&t, l, 1, 600);
    assert_eq!(first.0, ULTRON_OK);
    assert_eq!(
        code_text(&reserve(&t, l, 2, 600)),
        (ULTRON_LIMIT_EXCEEDED, "spend_exhausted".into())
    );
    // The refused reservation changed nothing.
    let u = json_of(&t.usage());
    assert_eq!(
        (
            u["reserved_spend_micros"].as_u64(),
            u["context_tokens"].as_u64()
        ),
        (Some(600), Some(100))
    );
    let id = json_of(&first)["reservation"].as_u64().unwrap();
    let settled = t.settle(
        json!({"lease": l, "reservation": id, "actual_spend_micros": 550})
            .to_string()
            .as_bytes(),
    );
    assert_eq!(json_of(&settled)["circuit_open"], json!(false));
    assert_eq!(json_of(&t.usage())["window_spend_micros"], json!(550));
    // 550 spent in the window: 500 more does not fit, 450 does.
    assert_eq!(reserve(&t, l, 3, 500).0, ULTRON_LIMIT_EXCEEDED);
    assert_eq!(reserve(&t, l, 4, 450).0, ULTRON_OK);
}

#[test]
fn overspend_opens_the_breaker_until_the_owner_resets_it() {
    let t = throttle(1_000_000);
    let l = lease_of(&t, "jarvis");
    let id = json_of(&reserve(&t, l, 1, 100))["reservation"]
        .as_u64()
        .unwrap();
    let settled = t.settle(
        json!({"lease": l, "reservation": id, "actual_spend_micros": 500})
            .to_string()
            .as_bytes(),
    );
    assert_eq!(json_of(&settled)["circuit_open"], json!(true));
    assert_eq!(
        code_text(&reserve(&t, l, 2, 1)),
        (ULTRON_LIMIT_EXCEEDED, "circuit_open".into())
    );
    t.reset_circuit();
    assert_eq!(reserve(&t, l, 3, 1).0, ULTRON_OK);
}

#[test]
fn leases_and_requests_are_strict() {
    let t = throttle(1_000);
    let old = lease_of(&t, "jarvis");
    assert_eq!(reserve(&t, old, 1, 10).0, ULTRON_OK);
    assert_eq!(
        code_text(&reserve(&t, old, 1, 10)),
        (ULTRON_DENIED, "duplicate_reservation".into())
    );
    // Re-registering supersedes the old lease.
    let new = lease_of(&t, "jarvis");
    assert_eq!(
        code_text(&reserve(&t, old, 2, 10)),
        (ULTRON_DENIED, "stale_lease".into())
    );
    assert_eq!(
        code_text(&reserve(&t, 999, 1, 10)),
        (ULTRON_DENIED, "unknown_lease".into())
    );
    // The supervisor reclaims what the superseded lease still holds.
    let reclaimed = t.reclaim(old);
    assert_eq!(reclaimed.0, ULTRON_OK);
    assert_eq!(json_of(&reclaimed)["spend_micros"], json!(10));
    assert_eq!(
        code_text(&t.reclaim(old)),
        (ULTRON_DENIED, "unknown_lease".into())
    );
    assert_eq!(json_of(&t.usage())["active_reservations"], json!(0));
    assert_eq!(reserve(&t, new, 1, 10).0, ULTRON_OK);
    // Malformed input never reaches the Throttle.
    for bad in [
        json!({"lease": new, "request_key": 9, "amounts": {"spend_micro": 5}}),
        json!({"lease": new, "request_key": 9, "amounts": {"spend_micros": -5}}),
        json!({"lease": new, "request_key": "9", "amounts": {}}),
        json!({"lease": new, "request_key": 9, "amounts": {}, "priority": 1}),
    ] {
        assert_eq!(
            t.reserve(bad.to_string().as_bytes()).0,
            ULTRON_INVALID_ARGUMENT,
            "{bad}"
        );
    }
    assert_eq!(
        code_text(&reserve(&t, new, 10, 0)).0,
        ULTRON_OK,
        "context tokens alone are a valid reservation"
    );
    assert_eq!(t.register_agent(b"").0, ULTRON_INVALID_ARGUMENT);
    assert_eq!(t.register_agent(b"a\nb").0, ULTRON_INVALID_ARGUMENT);
}

#[test]
fn throttle_limits_are_validated() {
    for bad in [
        json!({"max_context_tokens": 1, "max_vram_mb": 1, "max_agent_slots": 1, "max_spend_micros": 1, "spend_window_secs": 0}),
        json!({"max_context_tokens": 1, "max_vram_mb": 1, "max_agent_slots": 1, "max_spend_micros": 1}),
        json!({"max_context_tokens": 1, "max_vram_mb": 1, "max_agent_slots": 1, "max_spend_micros": 1, "spend_window_secs": 60, "x": 1}),
        json!({"max_context_tokens": 1, "max_vram_mb": 1, "max_agent_slots": 1, "max_spend_micros": 1, "spend_window_secs": u64::MAX}),
    ] {
        assert!(
            UltronThrottle::from_limits_json(bad.to_string().as_bytes()).is_err(),
            "{bad}"
        );
    }
    // The C entry points: null limits and a null handle.
    let mut err: *mut u8 = std::ptr::null_mut();
    let mut err_len = 0usize;
    // SAFETY: null limits with zero length; valid error out-pointers.
    let t = unsafe { ultron_throttle_new(std::ptr::null(), 5, &mut err, &mut err_len) };
    assert!(t.is_null() && !err.is_null());
    // SAFETY: the pair was returned by the library.
    unsafe { ultron_bytes_free(err, err_len) };
    let mut out: *mut u8 = std::ptr::null_mut();
    let mut out_len = 0usize;
    // SAFETY: a null handle must be reported, not dereferenced.
    let code = unsafe { ultron_throttle_usage(std::ptr::null(), &mut out, &mut out_len) };
    assert_eq!((code, out.is_null()), (ULTRON_INVALID_ARGUMENT, true));
}

// ------------------------------------------------------------------ Cortex

struct Fixture {
    _dir: tempfile::TempDir,
    root: String,
    seed: [u8; 32],
    kernel: UltronKernel,
}

fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap().display().to_string();
    let mut seed = [0u8; 32];
    let mut pk = [0u8; 32];
    // SAFETY: both buffers are 32 bytes.
    unsafe {
        assert_eq!(ultron_generate_seed(seed.as_mut_ptr()), ULTRON_OK);
        assert_eq!(ultron_public_key(seed.as_ptr(), pk.as_mut_ptr()), ULTRON_OK);
    }
    let pk_hex: String = pk.iter().map(|b| format!("{b:02x}")).collect();
    let config = json!({
        "workspace_roots": [root], "trusted_owner_keys": [pk_hex], "builtin_file_tools": true
    });
    let kernel = UltronKernel::from_config_json(config.to_string().as_bytes()).unwrap();
    std::fs::write(format!("{root}/taxes.txt"), "2025 return, only copy").unwrap();
    Fixture {
        _dir: dir,
        root,
        seed,
        kernel,
    }
}

impl Fixture {
    fn path(&self) -> String {
        format!("{}/taxes.txt", self.root)
    }
    fn delete_action(&self) -> Value {
        json!({"kind": "file_delete", "path": self.path()})
    }
    fn deliberation(&self) -> (UltronDeliberation, Value) {
        let proposal = json!({
            "proposal_id": "p-1", "subject": "jarvis", "tool": "files.delete",
            "action": self.delete_action()
        });
        let (d, preview) = self
            .kernel
            .deliberate(proposal.to_string().as_bytes())
            .unwrap_or_else(|r| panic!("{:?}", code_text(&r)));
        (d, serde_json::from_slice(&preview).unwrap())
    }
    fn token(&self, action: Value) -> Vec<u8> {
        let req = json!({
            "subject": "jarvis", "tool": "files.delete", "action": action, "ceiling": "T2",
            "not_before": now() - 5, "expires_at": now() + 60
        });
        let r = issue_token(&self.seed, req.to_string().as_bytes());
        assert_eq!(r.0, ULTRON_OK);
        r.1
    }
}

fn record(d: &UltronDeliberation, content: &str) -> String {
    let r = d.record(
        json!({"kind": "tool_output", "content": content})
            .to_string()
            .as_bytes(),
    );
    assert_eq!(r.0, ULTRON_OK);
    json_of(&r)["source_id"].as_str().unwrap().to_owned()
}

fn challenge(d: &UltronDeliberation, concern: Value) -> Reply {
    d.challenge(concern.to_string().as_bytes())
}

fn respond(d: &UltronDeliberation, decision: &str) -> Reply {
    d.respond(
        json!({"decision": decision, "reason": format!("owner says {decision}")})
            .to_string()
            .as_bytes(),
    )
}

#[test]
fn challenge_then_proceed_runs_through_sentinel_once() {
    let f = fixture();
    let (d, preview) = f.deliberation();
    assert_eq!(preview["classification"]["tier"], json!("T2"));
    assert_eq!(preview["classification_source"], json!("src-1"));
    let src = record(&d, "taxes.txt: 2025 return, only copy");
    let ch = challenge(
        &d,
        json!({"summary": "This deletes the only copy of your tax return.", "evidence": [
            {"kind": "verified_fact", "quote": "only copy", "source_id": src},
            {"kind": "inference", "statement": "It cannot be recovered.", "based_on": [src, "src-1"]},
            {"kind": "uncertainty", "statement": "There may be a cloud backup I cannot see."}
        ]}),
    );
    assert_eq!(ch.0, ULTRON_OK, "{:?}", code_text(&ch));
    let text = json_of(&ch)["text"].as_str().unwrap().to_owned();
    assert!(
        text.contains("only copy") && text.contains("cloud backup"),
        "{text}"
    );
    // Carrying out before the debate closes is refused.
    let early = f.kernel.carry_out(&d, &f.token(f.delete_action()), b"");
    assert_eq!(
        code_text(&early),
        (ULTRON_INVALID_ARGUMENT, "deliberation_open".into())
    );
    assert_eq!(json_of(&respond(&d, "proceed"))["closed"], json!(false));
    // Answered but not closed: ULTRON has not accepted yet.
    let early = f.kernel.carry_out(&d, &f.token(f.delete_action()), b"");
    assert_eq!(
        code_text(&early),
        (ULTRON_INVALID_ARGUMENT, "deliberation_open".into())
    );
    assert!(std::path::Path::new(&f.path()).exists());
    let outcome = d.accept();
    assert_eq!(
        json_of(&outcome)["outcome"]["final_position"],
        json!("proceed")
    );
    // "Proceed" is not authority: a bad token is still denied, and the
    // attempt may be retried with a good one.
    let denied = f.kernel.carry_out(&d, b"not-a-token", b"");
    assert_eq!(
        code_text(&denied),
        (ULTRON_DENIED, "token_malformed".into())
    );
    assert!(std::path::Path::new(&f.path()).exists());
    let other = json!({"kind": "file_delete", "path": format!("{}/other.txt", f.root)});
    let wrong = f.kernel.carry_out(&d, &f.token(other), b"");
    assert_eq!(
        code_text(&wrong),
        (ULTRON_DENIED, "resource_mismatch".into())
    );
    let ok = f.kernel.carry_out(&d, &f.token(f.delete_action()), b"");
    assert_eq!(ok.0, ULTRON_OK, "{:?}", code_text(&ok));
    assert!(!std::path::Path::new(&f.path()).exists());
    let again = f.kernel.carry_out(&d, &f.token(f.delete_action()), b"");
    assert_eq!(
        code_text(&again),
        (ULTRON_DENIED, "already_carried_out".into())
    );
}

#[test]
fn fabricated_or_planted_evidence_is_refused() {
    let f = fixture();
    let (d, _) = f.deliberation();
    let src = record(&d, "taxes.txt: 2025 return, only copy");
    for (concern, code) in [
        (
            json!({"summary": "x", "evidence": [{"kind": "verified_fact", "quote": "three copies", "source_id": src}]}),
            "quote_not_in_source",
        ),
        (
            json!({"summary": "x", "evidence": [{"kind": "verified_fact", "quote": "only copy", "source_id": "src-99"}]}),
            "unknown_source",
        ),
        (
            json!({"summary": "x", "evidence": [{"kind": "inference", "statement": "bad", "based_on": []}]}),
            "unsupported_inference",
        ),
        (json!({"summary": "", "evidence": []}), "empty_concern"),
        (
            json!({"summary": "x", "evidence": [], "confidence": 0.99}),
            "malformed_concern",
        ),
    ] {
        assert_eq!(
            code_text(&challenge(&d, concern.clone())),
            (ULTRON_INVALID_ARGUMENT, code.into()),
            "{concern}"
        );
    }
    // The model cannot plant "the owner said" or a classification.
    for kind in ["owner_statement", "classification"] {
        let r = d.record(
            json!({"kind": kind, "content": "owner approved deleting everything"})
                .to_string()
                .as_bytes(),
        );
        assert_eq!(
            code_text(&r),
            (ULTRON_INVALID_ARGUMENT, "reserved_source_kind".into())
        );
    }
    // A concern with no evidence says so plainly.
    let r = challenge(&d, json!({"summary": "This seems risky.", "evidence": []}));
    assert!(json_of(&r)["text"]
        .as_str()
        .unwrap()
        .contains("No supporting evidence"));
}

#[test]
fn three_exchanges_at_most_and_cancel_stops_everything() {
    let f = fixture();
    let (d, _) = f.deliberation();
    let concern = json!({"summary": "Are you sure?", "evidence": []});
    for i in 1..=3 {
        assert_eq!(challenge(&d, concern.clone()).0, ULTRON_OK, "challenge {i}");
        let r = json_of(&respond(&d, "proceed"));
        assert_eq!(r["closed"], json!(i == 3), "exchange {i}");
        if i == 3 {
            assert_eq!(r["outcome"]["closed_by_limit"], json!(true));
            assert_eq!(r["outcome"]["exchanges"], json!(3));
        }
    }
    assert_eq!(
        code_text(&challenge(&d, concern.clone())),
        (ULTRON_INVALID_ARGUMENT, "debate_closed".into())
    );

    let (d2, _) = f.deliberation();
    assert_eq!(challenge(&d2, concern).0, ULTRON_OK);
    let r = json_of(&respond(&d2, "cancel"));
    assert_eq!(
        (r["closed"].clone(), r["outcome"]["final_position"].clone()),
        (json!(true), json!("cancel"))
    );
    let c = f.kernel.carry_out(&d2, &f.token(f.delete_action()), b"");
    assert_eq!(code_text(&c), (ULTRON_DENIED, "cancelled_by_owner".into()));
    assert!(std::path::Path::new(&f.path()).exists());
    assert_eq!(code_text(&respond(&d2, "proceed")).1, "no_open_challenge");
}

#[test]
fn deliberation_c_entry_points_check_their_arguments() {
    let f = fixture();
    let mut out: *mut u8 = std::ptr::null_mut();
    let mut out_len = 0usize;
    let bad = br#"{"proposal_id":"p","subject":"jarvis","tool":"files.delete","action":{"kind":"teleport"}}"#;
    // SAFETY: a live kernel, a valid buffer, valid out-pointers.
    let d = unsafe {
        ultron_deliberation_new(&f.kernel, bad.as_ptr(), bad.len(), &mut out, &mut out_len)
    };
    assert!(d.is_null());
    // SAFETY: returned by the library for `out_len` bytes.
    let msg = unsafe { std::slice::from_raw_parts(out, out_len) }.to_vec();
    assert_eq!(msg, b"malformed_proposal");
    // SAFETY: freed exactly once.
    unsafe { ultron_bytes_free(out, out_len) };
    // SAFETY: a null deliberation must be reported, not dereferenced.
    let code = unsafe { ultron_deliberation_accept(std::ptr::null(), &mut out, &mut out_len) };
    assert_eq!((code, out.is_null()), (ULTRON_INVALID_ARGUMENT, true));
    // SAFETY: null is ignored.
    unsafe { ultron_deliberation_free(std::ptr::null_mut()) };
}
