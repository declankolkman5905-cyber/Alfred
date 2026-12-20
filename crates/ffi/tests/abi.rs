//! Drives the C ABI from Rust through raw pointers, as a foreign caller
//! would: built-in file tools on a real directory, symlink refusal,
//! revocation, and concurrent replay through the ABI.

use std::ffi::c_void;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Barrier};
use std::time::{SystemTime, UNIX_EPOCH};

use ultron_ffi::*;

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs()
}

/// Calls an `out`/`out_len` function and copies the result out.
fn call(f: impl FnOnce(*mut *mut u8, *mut usize) -> i32) -> (i32, Vec<u8>) {
    let mut out: *mut u8 = std::ptr::null_mut();
    let mut len = 0usize;
    let code = f(&mut out, &mut len);
    let data = if out.is_null() {
        Vec::new()
    } else {
        // SAFETY: the library returned this pair for `len` bytes.
        let v = unsafe { std::slice::from_raw_parts(out, len) }.to_vec();
        // SAFETY: returned by the library, freed exactly once.
        unsafe { ultron_bytes_free(out, len) };
        v
    };
    (code, data)
}

struct Owner {
    seed: [u8; 32],
    public_hex: String,
}

fn owner() -> Owner {
    let mut seed = [0u8; 32];
    let mut pk = [0u8; 32];
    // SAFETY: both buffers are 32 writable/readable bytes.
    unsafe {
        assert_eq!(ultron_generate_seed(seed.as_mut_ptr()), ULTRON_OK);
        assert_eq!(ultron_public_key(seed.as_ptr(), pk.as_mut_ptr()), ULTRON_OK);
    }
    Owner {
        seed,
        public_hex: pk.iter().map(|b| format!("{b:02x}")).collect(),
    }
}

struct Kernel(*mut UltronKernel);

// SAFETY: the ABI allows calls from any thread; the pointer is freed only
// in Drop, after every thread has joined.
unsafe impl Send for Kernel {}
// SAFETY: as above.
unsafe impl Sync for Kernel {}

impl Drop for Kernel {
    fn drop(&mut self) {
        // SAFETY: created by ultron_kernel_new, freed once.
        unsafe { ultron_kernel_free(self.0) };
    }
}

fn kernel(owner: &Owner, workspace: &str, extra: &str) -> Kernel {
    let cfg = format!(
        r#"{{"workspace_roots":["{workspace}"],"trusted_owner_keys":["{}"]{extra}}}"#,
        owner.public_hex
    );
    // SAFETY: valid buffer; null error pointers are allowed.
    let k = unsafe {
        ultron_kernel_new(
            cfg.as_ptr(),
            cfg.len(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    assert!(!k.is_null(), "kernel config rejected: {cfg}");
    Kernel(k)
}

fn token(owner: &Owner, tool: &str, action: &str, ceiling: &str) -> String {
    let req = format!(
        r#"{{"subject":"jarvis","tool":"{tool}","action":{action},"ceiling":"{ceiling}","not_before":{},"expires_at":{}}}"#,
        now() - 5,
        now() + 300
    );
    // SAFETY: seed is 32 bytes; request valid for its length.
    let (code, t) = call(|o, l| unsafe {
        ultron_issue_token(owner.seed.as_ptr(), req.as_ptr(), req.len(), o, l)
    });
    assert_eq!(code, ULTRON_OK, "{}", String::from_utf8_lossy(&t));
    String::from_utf8(t).unwrap()
}

fn execute(k: &Kernel, tool: &str, action: &str, token: &str, input: &[u8]) -> (i32, Vec<u8>) {
    let req =
        format!(r#"{{"subject":"jarvis","tool":"{tool}","action":{action},"token":"{token}"}}"#);
    // SAFETY: kernel live; buffers valid for their lengths.
    call(|o, l| unsafe {
        ultron_execute(
            k.0,
            req.as_ptr(),
            req.len(),
            input.as_ptr(),
            input.len(),
            o,
            l,
        )
    })
}

#[test]
fn builtin_file_tools_work_inside_the_workspace_and_refuse_symlinks() {
    let dir = tempfile::tempdir().unwrap();
    let root = std::fs::canonicalize(dir.path()).unwrap();
    let ws = root.join("ws");
    std::fs::create_dir(&ws).unwrap();
    std::fs::write(root.join("secret.txt"), b"secret").unwrap();
    std::os::unix::fs::symlink(root.join("secret.txt"), ws.join("link.txt")).unwrap();
    let ws = ws.to_str().unwrap();
    let o = owner();
    let k = kernel(&o, ws, r#","builtin_file_tools":true"#);

    let write = format!(r#"{{"kind":"file_write","path":"{ws}/note.txt","mode":"create_new"}}"#);
    let t = token(&o, "files.write", &write, "T1");
    assert_eq!(
        execute(&k, "files.write", &write, &t, b"remember the milk").0,
        ULTRON_OK
    );
    let read = format!(r#"{{"kind":"file_read","path":"{ws}/note.txt"}}"#);
    let t = token(&o, "files.read", &read, "T0");
    assert_eq!(
        execute(&k, "files.read", &read, &t, b""),
        (ULTRON_OK, b"remember the milk".to_vec())
    );

    let evil = format!(r#"{{"kind":"file_read","path":"{ws}/link.txt"}}"#);
    let t = token(&o, "files.read", &evil, "T0");
    let (code, msg) = execute(&k, "files.read", &evil, &t, b"");
    assert_eq!(code, ULTRON_TOOL_FAILED);
    assert!(String::from_utf8_lossy(&msg).contains("symlink"));
}

#[test]
fn revocation_and_bad_tokens_are_denials() {
    let o = owner();
    let k = kernel(&o, "/w", r#","builtin_file_tools":true"#);
    let read = r#"{"kind":"file_read","path":"/w/a"}"#;
    let t = token(&o, "files.read", read, "T0");
    // SAFETY: kernel live; token valid for its length.
    let revoked = unsafe { ultron_revoke_token(k.0, t.as_ptr(), t.len()) };
    assert_eq!(revoked, ULTRON_OK);
    assert_eq!(
        execute(&k, "files.read", read, &t, b""),
        (ULTRON_DENIED, b"token_revoked".to_vec())
    );
    assert_eq!(
        execute(&k, "files.read", read, "not-a-token", b""),
        (ULTRON_DENIED, b"token_malformed".to_vec())
    );
    // A token from an untrusted key.
    let stranger = owner();
    let t = token(&stranger, "files.read", read, "T0");
    assert_eq!(execute(&k, "files.read", read, &t, b"").0, ULTRON_DENIED);
}

#[test]
fn null_and_invalid_arguments_are_rejected() {
    // SAFETY: every pointer passed is null or valid; that is the point.
    unsafe {
        assert_eq!(
            ultron_generate_seed(std::ptr::null_mut()),
            ULTRON_INVALID_ARGUMENT
        );
        assert_eq!(
            ultron_public_key(std::ptr::null(), [0u8; 32].as_mut_ptr()),
            ULTRON_INVALID_ARGUMENT
        );
        assert!(ultron_kernel_new(
            std::ptr::null(),
            5,
            std::ptr::null_mut(),
            std::ptr::null_mut()
        )
        .is_null());
        assert_eq!(
            ultron_output_write(std::ptr::null_mut(), b"x".as_ptr(), 1),
            ULTRON_INVALID_ARGUMENT
        );
        assert_eq!(
            ultron_revoke_token(std::ptr::null(), b"x".as_ptr(), 1),
            ULTRON_INVALID_ARGUMENT
        );
    }
    let (code, msg) = call(|o, l| {
        let r = br#"{"kind":"file","path":"relative"}"#;
        // SAFETY: valid buffer and out pointers.
        unsafe { ultron_canonical_resource(r.as_ptr(), r.len(), o, l) }
    });
    assert_eq!(
        (code, msg),
        (ULTRON_INVALID_ARGUMENT, b"not_absolute".to_vec())
    );
}

unsafe extern "C" fn counting_tool(
    context: *mut c_void,
    _inv: *const u8,
    _inv_len: usize,
    _input: *const u8,
    _input_len: usize,
    output: *mut UltronOutput,
) -> i32 {
    // SAFETY: the test passes a pointer to an AtomicUsize that outlives the kernel.
    let calls = unsafe { &*(context as *const AtomicUsize) };
    calls.fetch_add(1, Ordering::SeqCst);
    // SAFETY: `output` is the pointer for this call.
    unsafe { ultron_output_write(output, b"ok".as_ptr(), 2) }
}

#[test]
fn concurrent_replays_through_the_abi_run_the_tool_once() {
    let o = owner();
    let k = Arc::new(kernel(&o, "/w", ""));
    let calls = Box::leak(Box::new(AtomicUsize::new(0)));
    // SAFETY: valid C string; context outlives the kernel (leaked).
    let rc = unsafe {
        ultron_register_tool(
            k.0,
            c"count.tool".as_ptr(),
            Some(counting_tool),
            calls as *const AtomicUsize as *mut c_void,
        )
    };
    assert_eq!(rc, ULTRON_OK);
    let action = r#"{"kind":"file_read","path":"/w/a"}"#;
    let t = token(&o, "count.tool", action, "T0");
    let n = 16;
    let barrier = Arc::new(Barrier::new(n));
    let handles: Vec<_> = (0..n)
        .map(|_| {
            let (k, barrier, t) = (Arc::clone(&k), Arc::clone(&barrier), t.clone());
            std::thread::spawn(move || {
                barrier.wait();
                execute(&k, "count.tool", action, &t, b"").0
            })
        })
        .collect();
    let codes: Vec<i32> = handles.into_iter().map(|h| h.join().unwrap()).collect();
    assert_eq!(codes.iter().filter(|&&c| c == ULTRON_OK).count(), 1);
    assert_eq!(codes.iter().filter(|&&c| c == ULTRON_DENIED).count(), n - 1);
    assert_eq!(calls.load(Ordering::SeqCst), 1);
}

#[test]
fn chess_solver_through_the_abi() {
    let fen = b"8/8/8/8/8/8/1k6/3K3R w - - 0 1";
    // SAFETY: valid buffers.
    let (code, json) =
        call(|o, l| unsafe { ultron_chess_solve(fen.as_ptr(), fen.len(), 5, 50_000_000, o, l) });
    assert_eq!(code, ULTRON_OK);
    let v: serde_json::Value = serde_json::from_slice(&json).unwrap();
    assert_eq!(v["outcome"], "mate");
    assert_eq!(v["moves"], 5);
    assert_eq!(v["method"], "full_width");
    assert!(v["line_san"]
        .as_array()
        .unwrap()
        .last()
        .unwrap()
        .as_str()
        .unwrap()
        .ends_with('#'));
    let bad = b"not a fen";
    // SAFETY: valid buffers.
    let (code, _) =
        call(|o, l| unsafe { ultron_chess_solve(bad.as_ptr(), bad.len(), 5, 1000, o, l) });
    assert_eq!(code, ULTRON_INVALID_ARGUMENT);
}

fn solve_json(req: &str) -> (i32, Vec<u8>) {
    // SAFETY: valid buffers.
    call(|o, l| unsafe { ultron_chess_solve_json(req.as_ptr(), req.len(), o, l) })
}

const MATE_IN_2: &str = "k7/8/2K5/8/8/8/8/7R w - - 0 1";

#[test]
fn chess_json_applies_defaults() {
    let (code, json) = solve_json(&format!(r#"{{"fen":"{MATE_IN_2}"}}"#));
    assert_eq!(code, ULTRON_OK);
    let v: serde_json::Value = serde_json::from_slice(&json).unwrap();
    assert_eq!(v["outcome"], "mate");
    assert_eq!(v["moves"], 2);
    assert_eq!(v["time_limit_ms"], 20_000);
    assert!(v["fen"].is_string() && v["notes"].is_array());
}

#[test]
fn chess_json_rejects_unknown_fields() {
    let (code, msg) = solve_json(&format!(r#"{{"fen":"{MATE_IN_2}","depth":3}}"#));
    assert_eq!(code, ULTRON_INVALID_ARGUMENT);
    assert!(!msg.is_empty());
}

#[test]
fn chess_json_rejects_out_of_range_values() {
    for field in [
        r#""time_limit_ms":0"#,
        r#""time_limit_ms":120001"#,
        r#""max_moves":0"#,
        r#""max_moves":11"#,
        r#""node_budget":0"#,
    ] {
        let (code, _) = solve_json(&format!(r#"{{"fen":"{MATE_IN_2}",{field}}}"#));
        assert_eq!(code, ULTRON_INVALID_ARGUMENT, "{field}");
    }
}

#[test]
fn chess_json_rejects_wrong_types_and_shapes() {
    for req in [
        format!(r#"{{"fen":"{MATE_IN_2}","max_moves":"3"}}"#),
        format!(r#"{{"fen":"{MATE_IN_2}","max_moves":2.5}}"#),
        r#"{"max_moves":3}"#.to_owned(),
        r#"{"fen":5}"#.to_owned(),
        format!(r#"["{MATE_IN_2}"]"#),
        "not json".to_owned(),
    ] {
        let (code, _) = solve_json(&req);
        assert_eq!(code, ULTRON_INVALID_ARGUMENT, "{req}");
    }
}

#[test]
fn chess_json_stops_at_the_time_limit() {
    let fen = "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 9";
    let req =
        format!(r#"{{"fen":"{fen}","max_moves":10,"node_budget":1000000000,"time_limit_ms":1}}"#);
    let (code, json) = solve_json(&req);
    assert_eq!(code, ULTRON_OK);
    let v: serde_json::Value = serde_json::from_slice(&json).unwrap();
    assert_eq!(v["outcome"], "unknown");
    assert_eq!(v["time_limit_ms"], 1);
    assert!(v["notes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|n| n == "stopped at the time limit"));
}
