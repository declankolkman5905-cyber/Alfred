# ULTRON 4.1 architecture

The subsystem set is frozen by the directive: Cortex, Rosetta IR,
Stratosphere, Keystone, Aegis (PDP), Sentinel (PEP), Aether-Bus, Throttle and
the Python harness. Nothing was added or removed; the chess solver is a pure
computation (no side effects) and therefore not an action.

## How a request flows

```
 model proposes ──► Rosetta IR action ──► (Cortex: optional push-back, ≤3 exchanges)
                                                │
 owner approves (Face ID) ──► Keystone token ───┤
                                                ▼
                         Sentinel (PEP) ── request ──► Aegis (PDP)
                              ▲                          │ 1. canonical validation (Rosetta)
                              │                          │ 2. classification (Stratosphere)
                              │                          │ 3. mandatory policy
                              │                          │ 4. token verify + consume (Keystone)
                              └── sealed decision ◄──────┘    one lock, atomic
                              │ verify seal, binding, deadline
                              ▼
                        tool runs (only on a permit)

 model calls ──► Throttle.reserve ──► call ──► Throttle.settle (overspend opens the breaker)
```

Classification is separate from authorization: Stratosphere says how bad an
action could be; only Aegis says whether it may run, and only with a token.

## Subsystems

| Subsystem | Code | Role |
|---|---|---|
| Rosetta IR | `crates/kernel/src/rosetta.rs` | Typed actions and resources, strict validation, canonical bytes |
| Stratosphere | `stratosphere.rs` | Deterministic tiers T0–T3 and reversibility; Unknown for anything ambiguous |
| Keystone | `keystone.rs` | Ed25519 capability tokens: trust, revocation, time window, single use |
| Aegis (PDP) | `aegis.rs` | The decision: validation, classification, mandatory policy, token scope, consumption; seals decisions |
| Sentinel (PEP) | `sentinel.rs` | The only path to a tool: checks the sealed decision, then runs the tool; symlink-safe file tools |
| Cortex | `cortex.rs` | Human Reconsideration Protocol with an evidence ledger |
| Throttle | `throttle.rs` | Context tokens, VRAM MB, agent slots, rolling spend (micro-dollars); leases with generations; circuit breaker |
| Aether-Bus | `aether_bus.rs` | Single-producer single-consumer ring in a shared memory-mapped file (Mac IPC) plus a context page pool |
| Clock | `clock.rs` | Injectable wall and monotonic clocks (tests use a manual clock; nothing sleeps) |
| Python harness | `python/ultron_harness` | Pydantic 2 contracts (strict, extra fields forbidden), pure-Python canonical encoder, ctypes bridge; `executor.py` holds the Kernel class that registers tools and executes requests |
| C ABI | `crates/ffi` | One interface for Swift and Python: `include/ultron.h` |
| UltronKit | `ios/UltronKit` | Swift package for the Jarvis app |

## Canonical resource encoding

Resource identity is a byte string; its hash is plain SHA-256 of those bytes.

```
FILE     0x01 || u64_be(len) || UTF-8(path)
NETWORK  0x02 || u64_be(len) || UTF-8(host) || u16_be(port)
PROCESS  0x03 || u64_be(len) || UTF-8(executable)
```

* Paths: non-empty, absolute, at most 4096 bytes, no control characters
  (U+0000–U+001F, U+007F–U+009F), valid UTF-8 (lone surrogates rejected). No
  Unicode normalization: NFC and NFD spellings are different identities.
  Ambiguous paths with `.`, `..` or empty (`//`) segments still encode, but
  Stratosphere classifies them as Unknown, which Aegis always denies.
* Hosts: lowercase ASCII letters, digits, `-` and `.`; labels of 1–63 bytes
  without leading or trailing `-`; at most 253 bytes; dotted-quad IPv4 only in
  strict form. Ports 1–65535.
* Any other kind is rejected (`UNKNOWN` never encodes).

`testvectors/canonical_resources.json` holds 16 valid, 22 invalid and 9
schema-invalid vectors, produced by `scripts/gen_canonical_vectors.sh` with
`printf`, `xxd` and `openssl` (no Rust or Python involved). Rust, Python and
Swift (through the native library) are all tested against it.

Action bytes (bound into Aegis requests) are `op || resource bytes || extra`:
op 1 read, 2 write, 3 delete, 4 connect, 5 execute; a write appends its mode
(1 create_new, 2 overwrite, 3 append); an execute appends `u64_be(argc)` and
each argument as `u64_be(len) || bytes`.

## Capability tokens (Keystone)

```
body = 0x01                              version
    || token_id[16]                      random
    || key_id[32]                        SHA-256("ULTRON-4.1/KEYSTONE/KEY-ID/v1\0" || public_key)
    || u64_be(len) || subject
    || u64_be(len) || tool
    || op[1]                             1..5 as above
    || resource_hash[32]                 SHA-256(canonical resource bytes)
    || ceiling[1]                        T0..T3 = 0..3
    || not_before u64_be                 Unix seconds
    || expires_at u64_be
signature = Ed25519(seed, "ULTRON-4.1/KEYSTONE/CAPABILITY-TOKEN/v1\0" || body)
token = body || signature                wire form: base64url, no padding
```

Verification uses `verify_strict`. Python tests build and sign tokens with the
`cryptography` package from this description, and Rust accepts them; Rust
tokens are parsed and verified field by field in Python.

## Decisions (Aegis → Sentinel)

Sentinel sends Aegis the request (request id, decision deadline, action bytes,
token). Aegis answers with a decision sealed by HMAC-SHA256 under a session key
created when the kernel starts, over a domain-separated message that binds the
decision to the request bytes. Sentinel denies a decision that is missing,
late, malformed, unsealed, sealed for another request, or already seen.

## Cortex: Human Reconsideration Protocol

* An evidence ledger records sources: tool output, observations and documents
  (from app code), owner statements (only through responses) and the kernel's
  classification.
* A concern lists evidence as verified facts (a quote that must occur verbatim
  in the cited entry), inferences (statements that must cite entries) and
  uncertainties. A concern without evidence says so plainly.
* At most three challenge/response exchanges; a cancel ends it; ULTRON may
  accept at any time. The outcome grants no authority: "proceed" goes through
  Sentinel with the owner's token.

## Throttle

Reservations are admitted against all four limits at once or not at all. The
spend limit counts reserved plus settled spend in a rolling window measured on
an injectable monotonic clock. Settling more than was reserved, or exceeding
the window, opens the circuit breaker. Each agent registration gets a new
generation; stale leases cannot reserve, and a supervisor reclaims what a dead
lease held.

## Aether-Bus

A file-backed `mmap` ring for one producer and one consumer process on the Mac:
a 4096-byte header (magic, version, capacity, maximum payload, head/tail and
owner words), 16-byte-aligned frames with a CRC-32 over position, length and
payload. A corrupt frame poisons the consumer instead of being delivered.
Roles are exclusive; a role held by a dead process can be taken over
(liveness by `kill(pid, 0)` returning `ESRCH`). Every `unsafe` block carries a
`SAFETY` comment, enforced workspace-wide by the
`clippy::undocumented_unsafe_blocks = "deny"` lint. It is **not** zero-copy:
payloads are copied word by word with atomic operations.

## Bridges

* **C ABI** (`crates/ffi`): JSON in, JSON out, opaque handles for the kernel,
  Throttle and deliberations. Status codes: OK, DENIED, TOOL_FAILED,
  INVALID_ARGUMENT, INTERNAL_ERROR, ALREADY_EXISTS, LIMIT_EXCEEDED.
* **Python** uses `ctypes` over that same C ABI rather than a PyO3 module (a
  change from the original plan): one audited boundary instead of two, Python
  tests exercise exactly what the iPhone uses, and `pip install -e ./python`
  stays pure Python. A missing library raises `NativeKernelUnavailable`; there
  is no fallback.
* **Swift** (`UltronKit`) wraps the C ABI from `UltronFFI.xcframework`
  (static libraries for iPhone, Simulator and Mac). Swift tool closures run
  through a C trampoline; a thrown error is reported as a tool failure.

## Design choices worth knowing

* Rust edition 2021, minimum Rust 1.85; `unsafe_op_in_unsafe_fn` denied.
* The chess crate forbids `unsafe` code. Its move generator matches the
  standard perft counts (start position to depth 5, Kiwipete and three
  more reference positions); the mate search is an AND/OR search with a
  transposition table, cross-checked against brute force up to mate in 3.
* The solver's transposition table is capped at 6M entries (about 150 MB):
  it is a cache, so a full table only slows the search, and the cap keeps a
  big node budget from exhausting an iPhone's memory.
* The built-in file tools are the only Sentinel tools the kernel ships;
  everything else is registered by the app.
