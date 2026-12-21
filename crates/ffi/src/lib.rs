//! C ABI for the ULTRON kernel.
//!
//! One surface serves both clients: the iPhone app (Swift, through the
//! `UltronKit` package and an XCFramework) and the Python harness (ctypes).
//! The C contract is `include/ultron.h`; keep the two in step.
//!
//! Rules every entry point follows:
//!
//! * No panic crosses the boundary: each body runs inside `catch_unwind`
//!   and reports [`ULTRON_INTERNAL_ERROR`].
//! * Null pointers are reported as [`ULTRON_INVALID_ARGUMENT`], never
//!   dereferenced. Output parameters are cleared before anything else.
//! * Buffers returned through `out`/`out_len` are allocated here and must be
//!   released with [`ultron_bytes_free`].
//! * Owner seeds are copied into zeroizing memory and wiped after use.
//! * A malformed request is a denial (`malformed_request`), not a crash and
//!   never a permit.
//!
//! The safe core ([`UltronKernel`]'s methods and the free functions without
//! the `ultron_` prefix) holds all logic; the `extern "C"` functions only
//! translate pointers.

use std::ffi::{c_char, c_void, CStr};
use std::fmt;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::de::DeserializeOwned;
use serde::Deserialize;
use serde_json::json;
use ultron_chess::{solve_mate_until, MateMethod, MateOutcome, Position};
use ultron_kernel::aegis::{Aegis, AuthorizationRequest};
use ultron_kernel::clock::SystemClock;
use ultron_kernel::cortex::Cortex;
use ultron_kernel::hex;
use ultron_kernel::keystone::{
    CapabilityToken, KeyRegistry, Keystone, KeystoneConfig, MandatoryPolicy, OwnerSigningKey,
    TokenError, TokenRequest,
};
use ultron_kernel::rosetta::{Action, Resource};
use ultron_kernel::sentinel::{
    ExecutionError, FileDeleteTool, FileReadTool, FileWriteTool, RegistrationError, Sentinel, Tool,
    ToolError, ToolInvocation,
};
use ultron_kernel::stratosphere::{Classification, StratospherePolicy, Tier};
use zeroize::Zeroizing;

mod cortex_abi;
mod throttle_abi;

pub use cortex_abi::*;
pub use throttle_abi::*;

/// Success; `out` holds the result.
pub const ULTRON_OK: i32 = 0;
/// Denied; `out` holds the reason code (UTF-8). The tool did not run.
pub const ULTRON_DENIED: i32 = 1;
/// Permitted, but the tool failed; `out` holds its message.
pub const ULTRON_TOOL_FAILED: i32 = 2;
/// A required pointer was null or an argument was invalid.
pub const ULTRON_INVALID_ARGUMENT: i32 = 3;
/// Internal error, including a caught panic.
pub const ULTRON_INTERNAL_ERROR: i32 = 4;
/// A tool with that name is already registered.
pub const ULTRON_ALREADY_EXISTS: i32 = 5;
/// Output exceeded the size limit.
pub const ULTRON_LIMIT_EXCEEDED: i32 = 6;

/// Largest output a tool callback may produce.
pub const MAX_TOOL_OUTPUT: usize = 64 << 20;
/// Largest JSON document accepted.
pub const MAX_JSON_BYTES: usize = 1 << 20;

static VERSION: &[u8] = b"ULTRON AI 4.1 (Sovereign Kernel Refined)\0";

fn default_timeout_ms() -> u64 {
    1_000
}
fn default_lifetime() -> u64 {
    3_600
}
fn default_max_read() -> u64 {
    16 << 20
}

/// Kernel configuration (strict JSON).
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KernelConfig {
    /// Absolute directories the agent works in (on iPhone: the App Group
    /// container).
    pub workspace_roots: Vec<String>,
    /// Paths no action may touch, whatever the token says.
    #[serde(default)]
    pub forbidden_prefixes: Vec<String>,
    /// Must stay false on iPhone.
    #[serde(default)]
    pub allow_process_execution: bool,
    /// Hex Ed25519 public keys allowed to issue capability tokens.
    pub trusted_owner_keys: Vec<String>,
    /// Authorization deadline.
    #[serde(default = "default_timeout_ms")]
    pub pdp_timeout_ms: u64,
    /// Longest token lifetime accepted.
    #[serde(default = "default_lifetime")]
    pub max_token_lifetime_secs: u64,
    /// Register the kernel's symlink-safe `files.read`, `files.write` and
    /// `files.delete` tools.
    #[serde(default)]
    pub builtin_file_tools: bool,
    /// Read limit for `files.read`.
    #[serde(default = "default_max_read")]
    pub max_read_bytes: u64,
    /// Optional absolute path for durable single-use and revocation state.
    /// Its parent must be a canonical, private (mode 0700) directory.
    /// When omitted, replay state remains in memory for compatibility.
    #[serde(default)]
    pub token_state_path: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ExecuteRequest {
    subject: String,
    tool: String,
    action: Action,
    token: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct IssueRequest {
    subject: String,
    tool: String,
    action: Action,
    ceiling: Tier,
    not_before: u64,
    expires_at: u64,
}

/// A kernel instance: Keystone, Aegis and Sentinel wired together.
pub struct UltronKernel {
    sentinel: Arc<Sentinel>,
    keystone: Arc<Keystone>,
    policy: StratospherePolicy,
    cortex: Cortex,
}

impl fmt::Debug for UltronKernel {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UltronKernel").finish_non_exhaustive()
    }
}

/// The result of a call: a status code and the bytes for `out`.
pub type Reply = (i32, Vec<u8>);

fn text(code: i32, s: impl Into<String>) -> Reply {
    (code, s.into().into_bytes())
}

fn ok_json(v: serde_json::Value) -> Reply {
    (ULTRON_OK, v.to_string().into_bytes())
}

/// Parses strict JSON within the size limit.
fn parse<T: DeserializeOwned>(json: &[u8]) -> Option<T> {
    if json.len() > MAX_JSON_BYTES {
        return None;
    }
    serde_json::from_slice(json).ok()
}

fn classification_json(c: &Classification) -> serde_json::Value {
    match c {
        Classification::Classified {
            tier,
            reversibility,
            reasons,
        } => {
            json!({"classified": true, "tier": tier, "reversibility": reversibility, "reasons": reasons})
        }
        Classification::Unknown { reason } => json!({"classified": false, "reason": reason}),
    }
}

impl UltronKernel {
    /// Builds a kernel from JSON configuration.
    pub fn from_config_json(config: &[u8]) -> Result<Self, String> {
        if config.len() > MAX_JSON_BYTES {
            return Err("configuration too large".into());
        }
        let cfg: KernelConfig =
            serde_json::from_slice(config).map_err(|e| format!("invalid configuration: {e}"))?;
        Self::new(cfg)
    }

    /// Builds a kernel.
    pub fn new(cfg: KernelConfig) -> Result<Self, String> {
        if cfg.trusted_owner_keys.is_empty() {
            return Err("at least one trusted owner key is required".into());
        }
        let mut registry = KeyRegistry::new();
        for k in &cfg.trusted_owner_keys {
            let key = hex::decode_array::<32>(k)
                .ok_or_else(|| "owner keys must be 64 hex characters".to_string())?;
            registry
                .trust(&key)
                .map_err(|e| format!("owner key rejected: {e}"))?;
        }
        let keystone_config = KeystoneConfig {
            max_lifetime_secs: cfg.max_token_lifetime_secs,
            clock_skew_secs: 0,
        };
        let clock = Arc::new(SystemClock::new());
        let mut forbidden_prefixes = cfg.forbidden_prefixes.clone();
        let keystone = Arc::new(match cfg.token_state_path.as_deref() {
            Some(path) => {
                let state_path = Path::new(path);
                let state_parent = state_path.parent().ok_or_else(|| {
                    "token state path must name a file inside a private directory".to_string()
                })?;
                let canonical_parent = std::fs::canonicalize(state_parent).map_err(|_| {
                    "token state directory must already exist and be canonical".to_string()
                })?;
                if canonical_parent.as_path() != state_parent {
                    return Err("token state directory must be canonical and symlink-free".into());
                }
                // The journal, its lock file and compaction temps are private
                // kernel state, never resources an agent tool may read/write.
                forbidden_prefixes.push(canonical_parent.to_string_lossy().into_owned());
                Keystone::with_state_file(registry, keystone_config, clock, state_path).map_err(
                    |_| "persistent token state could not be opened or validated".to_string(),
                )?
            }
            None => Keystone::new(registry, keystone_config, clock),
        });
        let policy = StratospherePolicy::with_workspace(cfg.workspace_roots.iter().cloned());
        let mandatory = MandatoryPolicy {
            forbidden_prefixes,
            allow_process_execution: cfg.allow_process_execution,
        };
        let aegis = Arc::new(
            Aegis::new(policy.clone(), mandatory, Arc::clone(&keystone))
                .map_err(|e| format!("invalid policy: {e}"))?,
        );
        let timeout = cfg.pdp_timeout_ms.saturating_mul(1_000_000);
        let sentinel = Arc::new(
            Sentinel::with_local_aegis(aegis, Arc::new(SystemClock::new()), timeout)
                .map_err(|e| format!("cannot start Sentinel: {e}"))?,
        );
        if cfg.builtin_file_tools {
            let reg = |name: &str, tool: Arc<dyn Tool>| {
                sentinel
                    .register_tool(name, tool)
                    .map_err(|e| format!("{e:?}"))
            };
            reg(
                "files.read",
                Arc::new(FileReadTool {
                    max_bytes: cfg.max_read_bytes,
                }),
            )?;
            reg("files.write", Arc::new(FileWriteTool))?;
            reg("files.delete", Arc::new(FileDeleteTool))?;
        }
        // Cortex shares Aegis's policy (so previews match decisions) and
        // carries out through the same Sentinel as `execute`.
        let cortex = Cortex::new(policy.clone(), Arc::clone(&sentinel));
        Ok(Self {
            sentinel,
            keystone,
            policy,
            cortex,
        })
    }

    /// Registers a tool.
    pub fn register(&self, name: &str, tool: Arc<dyn Tool>) -> i32 {
        match self.sentinel.register_tool(name, tool) {
            Ok(()) => ULTRON_OK,
            Err(RegistrationError::AlreadyRegistered) => ULTRON_ALREADY_EXISTS,
            Err(_) => ULTRON_INVALID_ARGUMENT,
        }
    }

    /// Authorizes and, only on a permit, runs a tool.
    pub fn execute(&self, request: &[u8], input: &[u8]) -> Reply {
        if request.len() > MAX_JSON_BYTES {
            return text(ULTRON_DENIED, "malformed_request");
        }
        let Ok(req) = serde_json::from_slice::<ExecuteRequest>(request) else {
            return text(ULTRON_DENIED, "malformed_request");
        };
        // An undecodable token becomes an empty one, which Aegis denies as
        // malformed: every token problem is decided in one place.
        let token = CapabilityToken::from_wire(&req.token)
            .map(|t| t.to_bytes())
            .unwrap_or_default();
        let auth = match AuthorizationRequest::new(&req.subject, &req.tool, req.action, token) {
            Ok(a) => a,
            Err(e) => return text(ULTRON_INTERNAL_ERROR, e.to_string()),
        };
        match self.sentinel.execute(&auth, input) {
            Ok(out) => (ULTRON_OK, out),
            Err(ExecutionError::Denied(reason)) => text(ULTRON_DENIED, reason.code()),
            Err(ExecutionError::ToolFailed(ToolError(msg))) => text(ULTRON_TOOL_FAILED, msg),
        }
    }

    /// Classification preview (authorizes nothing).
    pub fn classify(&self, action: &[u8]) -> Reply {
        let Some(action) = parse::<Action>(action) else {
            return text(ULTRON_INVALID_ARGUMENT, "malformed_action");
        };
        ok_json(classification_json(&self.policy.classify(&action)))
    }

    /// Revokes a token (given in wire form) before it expires.
    pub fn revoke(&self, token_wire: &[u8]) -> i32 {
        let Ok(s) = std::str::from_utf8(token_wire) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        match CapabilityToken::from_wire(s) {
            Ok(token) => match self.keystone.verify(&token.to_bytes()) {
                Ok(verified) => match self
                    .keystone
                    .revoke_token(verified.claims().token_id, verified.claims().expires_at)
                {
                    Ok(()) => ULTRON_OK,
                    Err(_) => ULTRON_INTERNAL_ERROR,
                },
                Err(TokenError::StateUnavailable) => ULTRON_INTERNAL_ERROR,
                Err(_) => ULTRON_DENIED,
            },
            Err(_) => ULTRON_INVALID_ARGUMENT,
        }
    }
}

/// Canonical bytes of a resource (cross-language parity checks).
pub fn canonical_resource(resource_json: &[u8]) -> Reply {
    let Ok(r) = serde_json::from_slice::<Resource>(resource_json) else {
        return text(ULTRON_INVALID_ARGUMENT, "malformed_resource");
    };
    match r.canonical_bytes() {
        Ok(b) => (ULTRON_OK, b),
        Err(e) => text(ULTRON_INVALID_ARGUMENT, e.code()),
    }
}

/// Issues a capability token with an owner seed. On iPhone the seed comes
/// from the Keychain behind Face ID, read only for this call.
pub fn issue_token(seed: &[u8; 32], request: &[u8]) -> Reply {
    let Ok(req) = serde_json::from_slice::<IssueRequest>(request) else {
        return text(ULTRON_INVALID_ARGUMENT, "malformed_issue_request");
    };
    let owner = OwnerSigningKey::from_seed(*seed);
    let tr = TokenRequest::for_action(
        &req.subject,
        &req.tool,
        &req.action,
        req.ceiling,
        req.not_before,
        req.expires_at,
    );
    match owner.issue(&tr) {
        Ok(t) => (ULTRON_OK, t.to_wire().into_bytes()),
        Err(e) => text(ULTRON_INVALID_ARGUMENT, e.to_string()),
    }
}

/// Solves "forced mate in N" for a FEN position; returns JSON.
pub fn chess_solve(fen: &[u8], max_moves: u8, node_budget: u64) -> Reply {
    chess_reply(fen, max_moves, node_budget, None)
}

/// Most `max_moves` the JSON entry point accepts.
const JSON_MAX_MOVES: u64 = 10;
/// Longest `time_limit_ms` the JSON entry point accepts.
const JSON_MAX_TIME_MS: u64 = 120_000;

/// The request of `ultron_chess_solve_json`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ChessRequest {
    fen: String,
    max_moves: Option<u64>,
    node_budget: Option<u64>,
    time_limit_ms: Option<u64>,
}

/// Like `chess_solve`, from a JSON request, with a wall-clock limit.
pub fn chess_solve_json(request: &[u8]) -> Reply {
    let started = Instant::now();
    // Parsed straight into the struct so serde refuses a repeated field (a
    // `serde_json::Value` would keep only the last copy). A derived struct
    // would also accept a JSON array, so insist on an object first.
    let is_object = request.iter().find(|b| !b.is_ascii_whitespace()) == Some(&b'{');
    let req = if is_object {
        parse::<ChessRequest>(request)
    } else {
        None
    };
    let Some(req) = req else {
        return text(
            ULTRON_INVALID_ARGUMENT,
            "request must be a JSON object with fen, and optionally max_moves, node_budget, time_limit_ms",
        );
    };
    let max_moves = req.max_moves.unwrap_or(5);
    if !(1..=JSON_MAX_MOVES).contains(&max_moves) {
        return text(ULTRON_INVALID_ARGUMENT, "max_moves must be 1 to 10");
    }
    let node_budget = req.node_budget.unwrap_or(2_000_000);
    if node_budget < 1 {
        return text(ULTRON_INVALID_ARGUMENT, "node_budget must be at least 1");
    }
    let time_limit_ms = req.time_limit_ms.unwrap_or(20_000);
    if !(1..=JSON_MAX_TIME_MS).contains(&time_limit_ms) {
        return text(ULTRON_INVALID_ARGUMENT, "time_limit_ms must be 1 to 120000");
    }
    let deadline = started + Duration::from_millis(time_limit_ms);
    // In range 1..=10 by the check above.
    chess_reply(
        req.fen.as_bytes(),
        max_moves as u8,
        node_budget,
        Some((deadline, time_limit_ms)),
    )
}

/// Builds the reply for both chess entry points. `limit` is the deadline and
/// the milliseconds it was derived from, which the reply echoes.
fn chess_reply(
    fen: &[u8],
    max_moves: u8,
    node_budget: u64,
    limit: Option<(Instant, u64)>,
) -> Reply {
    let Ok(fen) = std::str::from_utf8(fen) else {
        return text(ULTRON_INVALID_ARGUMENT, "fen must be UTF-8");
    };
    let (pos, notes) = match Position::from_fen_with_notes(fen) {
        Ok(p) => p,
        Err(e) => return text(ULTRON_INVALID_ARGUMENT, e.to_string()),
    };
    let r = solve_mate_until(&pos, max_moves, node_budget, limit.map(|l| l.0));
    let mut all_notes = notes;
    all_notes.extend(r.notes.iter().cloned());
    let method = |m: MateMethod| match m {
        MateMethod::FullWidth => "full_width",
        MateMethod::ForcingChecks => "forcing_checks",
    };
    let mut v = match r.outcome {
        MateOutcome::Mate {
            moves,
            method: m,
            no_mate_below,
        } => {
            json!({"outcome": "mate", "moves": moves, "method": method(m), "no_mate_below": no_mate_below})
        }
        MateOutcome::NoMate { within } => json!({"outcome": "no_mate", "within": within}),
        MateOutcome::Unknown { no_mate_below } => {
            json!({"outcome": "unknown", "no_mate_below": no_mate_below})
        }
        MateOutcome::AlreadyCheckmate => json!({"outcome": "already_checkmate"}),
        MateOutcome::Stalemate => json!({"outcome": "stalemate"}),
    };
    v["line_uci"] = json!(r.line_uci);
    v["line_san"] = json!(r.line_san);
    v["nodes"] = json!(r.nodes);
    v["notes"] = json!(all_notes);
    v["fen"] = json!(pos.to_fen());
    if let Some((_, ms)) = limit {
        v["time_limit_ms"] = json!(ms);
    }
    (ULTRON_OK, v.to_string().into_bytes())
}

/// Collects a tool callback's output.
pub struct UltronOutput {
    buf: Vec<u8>,
    overflow: bool,
}

impl fmt::Debug for UltronOutput {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UltronOutput")
            .field("len", &self.buf.len())
            .finish()
    }
}

/// A tool implemented outside Rust. See `ultron.h` for the contract.
pub type UltronToolFn = unsafe extern "C" fn(
    context: *mut c_void,
    invocation_json: *const u8,
    invocation_len: usize,
    input: *const u8,
    input_len: usize,
    output: *mut UltronOutput,
) -> i32;

struct CallbackTool {
    name: String,
    callback: UltronToolFn,
    context: *mut c_void,
}

// SAFETY: `ultron.h` requires `context` to be safe to use from any thread
// for as long as the kernel lives; the kernel never dereferences it, it only
// passes it back to `callback`.
unsafe impl Send for CallbackTool {}
// SAFETY: as above; the header also requires callbacks to tolerate
// concurrent invocations.
unsafe impl Sync for CallbackTool {}

impl Tool for CallbackTool {
    fn invoke(&self, call: &ToolInvocation<'_>) -> Result<Vec<u8>, ToolError> {
        let invocation = json!({
            "tool": self.name,
            "subject": call.subject,
            "action": call.action,
            "tier": call.permit.tier(),
            "request_id": hex::encode(&call.permit.request_id()),
            "decision_id": hex::encode(&call.permit.decision_id()),
            "token_id": hex::encode(&call.permit.token_id()),
        })
        .to_string();
        let mut out = UltronOutput {
            buf: Vec::new(),
            overflow: false,
        };
        // SAFETY: the callback contract in `ultron.h`: it receives valid
        // pointers for the stated lengths, which live until it returns, and
        // `out` is valid for `ultron_output_write` during the call only.
        let rc = unsafe {
            (self.callback)(
                self.context,
                invocation.as_ptr(),
                invocation.len(),
                call.input.as_ptr(),
                call.input.len(),
                &mut out,
            )
        };
        if out.overflow {
            return Err(ToolError("tool output exceeded the size limit".into()));
        }
        if rc == 0 {
            Ok(out.buf)
        } else if out.buf.is_empty() {
            Err(ToolError(format!(
                "tool {} failed with code {rc}",
                self.name
            )))
        } else {
            Err(ToolError(String::from_utf8_lossy(&out.buf).into_owned()))
        }
    }
}

fn guard(f: impl FnOnce() -> i32) -> i32 {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(ULTRON_INTERNAL_ERROR)
}

/// Views `len` bytes at `ptr`; `None` if `ptr` is null and `len > 0`.
///
/// # Safety
/// `ptr` must be null or valid for reads of `len` bytes for `'a`.
unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Option<&'a [u8]> {
    if len == 0 {
        return Some(&[]);
    }
    if ptr.is_null() || len > isize::MAX as usize {
        return None;
    }
    // SAFETY: non-null, and the caller guarantees `len` readable bytes.
    Some(unsafe { std::slice::from_raw_parts(ptr, len) })
}

/// Clears an output pair. Returns false if either pointer is null.
///
/// # Safety
/// Non-null pointers must be valid for writes.
unsafe fn clear(out: *mut *mut u8, out_len: *mut usize) -> bool {
    if out.is_null() || out_len.is_null() {
        return false;
    }
    // SAFETY: both non-null and valid for writes per the caller.
    unsafe {
        *out = std::ptr::null_mut();
        *out_len = 0;
    }
    true
}

/// Hands `reply` to the caller and returns its code.
///
/// # Safety
/// `out` and `out_len` must be valid for writes (checked by [`clear`]).
unsafe fn give(out: *mut *mut u8, out_len: *mut usize, reply: Reply) -> i32 {
    let (code, data) = reply;
    let boxed = data.into_boxed_slice();
    let len = boxed.len();
    let ptr = Box::into_raw(boxed) as *mut u8;
    // SAFETY: valid for writes per the caller.
    unsafe {
        *out = ptr;
        *out_len = len;
    }
    code
}

/// Kernel version, a static NUL-terminated string.
#[no_mangle]
pub extern "C" fn ultron_version() -> *const c_char {
    VERSION.as_ptr().cast()
}

/// Creates a kernel from JSON configuration. Returns null on failure and,
/// if `error_out` is non-null, a message to free with `ultron_bytes_free`.
///
/// # Safety
/// `config` must be valid for `config_len` bytes; `error_out`/`error_len`
/// must be null or valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_kernel_new(
    config: *const u8,
    config_len: usize,
    error_out: *mut *mut u8,
    error_len: *mut usize,
) -> *mut UltronKernel {
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller contract.
        let has_error_out = unsafe { clear(error_out, error_len) };
        // SAFETY: caller contract.
        let cfg = unsafe { bytes(config, config_len) };
        let built = match cfg {
            None => Err("configuration pointer is null".to_string()),
            Some(c) => UltronKernel::from_config_json(c),
        };
        match built {
            Ok(k) => Box::into_raw(Box::new(k)),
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

/// Destroys a kernel. Null is ignored. No other call may use the kernel
/// concurrently or afterwards. Tool contexts are not freed.
///
/// # Safety
/// `kernel` must be null or a pointer returned by `ultron_kernel_new` that
/// has not been freed.
#[no_mangle]
pub unsafe extern "C" fn ultron_kernel_free(kernel: *mut UltronKernel) {
    if kernel.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller contract: a live pointer from `Box::into_raw`.
        drop(unsafe { Box::from_raw(kernel) });
    }));
}

/// Registers a tool callback under `name` (a NUL-terminated identifier).
///
/// # Safety
/// `kernel` must be live; `name` a valid C string; `callback` and `context`
/// must satisfy the contract in `ultron.h` for the kernel's lifetime.
#[no_mangle]
pub unsafe extern "C" fn ultron_register_tool(
    kernel: *const UltronKernel,
    name: *const c_char,
    callback: Option<UltronToolFn>,
    context: *mut c_void,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract: null or live.
        let Some(k) = (unsafe { kernel.as_ref() }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        let Some(callback) = callback else {
            return ULTRON_INVALID_ARGUMENT;
        };
        if name.is_null() {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: non-null, NUL-terminated per the caller.
        let Ok(name) = (unsafe { CStr::from_ptr(name) }).to_str() else {
            return ULTRON_INVALID_ARGUMENT;
        };
        k.register(
            name,
            Arc::new(CallbackTool {
                name: name.to_owned(),
                callback,
                context,
            }),
        )
    })
}

/// Appends bytes to a tool's output. Valid only inside the callback that
/// received `output`.
///
/// # Safety
/// `output` must be the pointer passed to the running callback; `data` must
/// be valid for `len` bytes.
#[no_mangle]
pub unsafe extern "C" fn ultron_output_write(
    output: *mut UltronOutput,
    data: *const u8,
    len: usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        let Some(out) = (unsafe { output.as_mut() }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: caller contract.
        let Some(chunk) = (unsafe { bytes(data, len) }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        if out.buf.len().saturating_add(chunk.len()) > MAX_TOOL_OUTPUT {
            out.overflow = true;
            return ULTRON_LIMIT_EXCEEDED;
        }
        out.buf.extend_from_slice(chunk);
        ULTRON_OK
    })
}

/// Authorizes a request (JSON: subject, tool, action, token) and runs the
/// tool only on a permit.
///
/// # Safety
/// `kernel` must be live; buffers valid for their lengths; `out`/`out_len`
/// valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_execute(
    kernel: *const UltronKernel,
    request: *const u8,
    request_len: usize,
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
        let (Some(k), Some(req), Some(inp)) = (
            unsafe { kernel.as_ref() },
            unsafe { bytes(request, request_len) },
            unsafe { bytes(input, input_len) },
        ) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, k.execute(req, inp)) }
    })
}

/// Classification preview for an action (JSON). Authorizes nothing.
///
/// # Safety
/// As for `ultron_execute`.
#[no_mangle]
pub unsafe extern "C" fn ultron_classify(
    kernel: *const UltronKernel,
    action: *const u8,
    action_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let (Some(k), Some(a)) = (unsafe { kernel.as_ref() }, unsafe {
            bytes(action, action_len)
        }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, k.classify(a)) }
    })
}

/// Revokes a token given in wire form.
///
/// # Safety
/// `kernel` must be live; `token` valid for `token_len` bytes.
#[no_mangle]
pub unsafe extern "C" fn ultron_revoke_token(
    kernel: *const UltronKernel,
    token: *const u8,
    token_len: usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        let (Some(k), Some(t)) = (unsafe { kernel.as_ref() }, unsafe {
            bytes(token, token_len)
        }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        k.revoke(t)
    })
}

/// Canonical bytes of a resource (JSON).
///
/// # Safety
/// Buffers valid for their lengths; `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_canonical_resource(
    resource: *const u8,
    resource_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let Some(r) = (unsafe { bytes(resource, resource_len) }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, canonical_resource(r)) }
    })
}

/// Fills `seed_out` with a fresh random owner seed (32 bytes).
///
/// # Safety
/// `seed_out` must be valid for 32 bytes of writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_generate_seed(seed_out: *mut u8) -> i32 {
    guard(|| {
        if seed_out.is_null() {
            return ULTRON_INVALID_ARGUMENT;
        }
        let Ok(key) = OwnerSigningKey::generate() else {
            return ULTRON_INTERNAL_ERROR;
        };
        let seed = key.export_seed();
        // SAFETY: non-null and valid for 32 bytes per the caller.
        unsafe { std::ptr::copy_nonoverlapping(seed.as_ptr(), seed_out, 32) };
        ULTRON_OK
    })
}

/// Copies a 32-byte seed from caller memory into zeroizing storage.
///
/// # Safety
/// `seed` must be null or valid for 32 bytes.
unsafe fn read_seed(seed: *const u8) -> Option<Zeroizing<[u8; 32]>> {
    if seed.is_null() {
        return None;
    }
    let mut s = Zeroizing::new([0u8; 32]);
    // SAFETY: non-null and valid for 32 bytes per the caller.
    unsafe { std::ptr::copy_nonoverlapping(seed, s.as_mut_ptr(), 32) };
    Some(s)
}

/// Writes the Ed25519 public key (32 bytes) for an owner seed.
///
/// # Safety
/// `seed` valid for 32 bytes; `public_key_out` valid for 32 bytes of writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_public_key(seed: *const u8, public_key_out: *mut u8) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        let Some(seed) = (unsafe { read_seed(seed) }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        if public_key_out.is_null() {
            return ULTRON_INVALID_ARGUMENT;
        }
        let pk = OwnerSigningKey::from_seed(*seed).public_key();
        // SAFETY: non-null and valid for 32 bytes per the caller.
        unsafe { std::ptr::copy_nonoverlapping(pk.as_ptr(), public_key_out, 32) };
        ULTRON_OK
    })
}

/// Issues a capability token (wire form in `out`) for a JSON request:
/// subject, tool, action, ceiling ("T0".."T3"), not_before, expires_at.
///
/// # Safety
/// `seed` valid for 32 bytes; other buffers valid for their lengths;
/// `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_issue_token(
    seed: *const u8,
    request: *const u8,
    request_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let (Some(seed), Some(req)) = (unsafe { read_seed(seed) }, unsafe {
            bytes(request, request_len)
        }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, issue_token(&seed, req)) }
    })
}

/// Looks for a forced mate (JSON result). `max_moves` is capped at 10.
///
/// # Safety
/// `fen` valid for `fen_len` bytes; `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_chess_solve(
    fen: *const u8,
    fen_len: usize,
    max_moves: u8,
    node_budget: u64,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let Some(f) = (unsafe { bytes(fen, fen_len) }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, chess_solve(f, max_moves, node_budget)) }
    })
}

/// Like `ultron_chess_solve`, from a JSON request: {"fen", "max_moves"
/// 1-10 (default 5), "node_budget" >= 1 (default 2000000), "time_limit_ms"
/// 1-120000 (default 20000)}. Unknown fields or bad values are refused.
///
/// # Safety
/// `request` valid for `request_len` bytes; `out`/`out_len` valid for writes.
#[no_mangle]
pub unsafe extern "C" fn ultron_chess_solve_json(
    request: *const u8,
    request_len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        // SAFETY: caller contract.
        if !unsafe { clear(out, out_len) } {
            return ULTRON_INVALID_ARGUMENT;
        }
        // SAFETY: caller contract.
        let Some(r) = (unsafe { bytes(request, request_len) }) else {
            return ULTRON_INVALID_ARGUMENT;
        };
        // SAFETY: checked by `clear`.
        unsafe { give(out, out_len, chess_solve_json(r)) }
    })
}

/// Frees a buffer returned through `out`/`out_len`. Null is ignored.
///
/// # Safety
/// `ptr`/`len` must be exactly a pair returned by this library, freed once.
#[no_mangle]
pub unsafe extern "C" fn ultron_bytes_free(ptr: *mut u8, len: usize) {
    if ptr.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: the pair came from `Box::<[u8]>::into_raw` in `give`.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) });
    }));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_matches_kernel() {
        assert_eq!(
            &VERSION[..VERSION.len() - 1],
            ultron_kernel::KERNEL_VERSION.as_bytes()
        );
        assert_eq!(VERSION.last(), Some(&0));
    }

    #[test]
    fn revocation_requires_a_trusted_signed_token() {
        use std::time::{SystemTime, UNIX_EPOCH};

        let trusted = OwnerSigningKey::generate().unwrap();
        let untrusted = OwnerSigningKey::generate().unwrap();
        let trusted_seed = trusted.export_seed();
        let untrusted_seed = untrusted.export_seed();
        let config = json!({
            "workspace_roots": ["/w"],
            "trusted_owner_keys": [hex::encode(trusted.public_key())]
        });
        let kernel = UltronKernel::from_config_json(config.to_string().as_bytes()).unwrap();
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs();
        let request = json!({
            "subject": "jarvis",
            "tool": "files.read",
            "action": {"kind": "file_read", "path": "/w/a"},
            "ceiling": "T0",
            "not_before": now.saturating_sub(1),
            "expires_at": now + 60
        });
        let request_bytes = request.to_string();

        let forged = issue_token(&untrusted_seed, request_bytes.as_bytes());
        assert_eq!(forged.0, ULTRON_OK);
        assert_eq!(kernel.revoke(forged.1.as_bytes()), ULTRON_DENIED);

        let valid = issue_token(&trusted_seed, request_bytes.as_bytes());
        assert_eq!(valid.0, ULTRON_OK);
        assert_eq!(kernel.revoke(valid.1.as_bytes()), ULTRON_OK);
    }

    #[test]
    fn config_is_strict() {
        assert!(UltronKernel::from_config_json(b"{}").is_err());
        assert!(UltronKernel::from_config_json(
            br#"{"workspace_roots":["/w"],"trusted_owner_keys":[],"extra":1}"#
        )
        .is_err());
        assert!(UltronKernel::from_config_json(
            br#"{"workspace_roots":["/w"],"trusted_owner_keys":[]}"#
        )
        .is_err());
        assert!(UltronKernel::from_config_json(
            br#"{"workspace_roots":["/w"],"trusted_owner_keys":["zz"]}"#
        )
        .is_err());
    }
}
