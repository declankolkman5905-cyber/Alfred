# ULTRON AI 4.1: audit, repair and installation report

Date: 2026-12-19 (work continued on 2026-12-20). Branch: `feature/ultron-4.1-audit-installation` (not pushed;
`main` untouched). Target: install on iPhone, developed on a Mac (the
directive's Windows phase was replaced by Mac and iPhone equivalents, as asked).

Status words: **PASS** (built and verified by a check that ran here),
**PARTIAL** (works with a stated gap), **FAIL** (not delivered, with the
reason), **NOT TESTED** (written but not run, usually because it needs Xcode,
an iPhone, or GitHub).

## 1. Starting point

* **No ULTRON code existed.** There was no ULTRON repository on this Mac or in
  the files provided, so nothing could be repaired: ULTRON 4.1 was built from
  the directive's specification, keeping its frozen architecture.
* **Jarvis.ipa** (the existing app) was analysed; findings in section 2. An
  `.ipa` is a compiled, unsigned app: it can be read but not rebuilt or
  modified. The Jarvis **source** (`Jarvis-main.zip`) could not be opened:
  macOS blocks this session from the Downloads folder, and the file was not on
  the Desktop at the last check.
* **"The 30-something projects"**: on 2026-12-20 the owner clarified that
  these are the directive's tasks. Every one is mapped in section 4.

## 2. Jarvis.ipa findings

* Swift app `com.myjarvis.app`, iOS 17 or newer, unsigned (needs signing to
  install).
* `JarvisBroadcast` ReplayKit extension sharing the screen through the App
  Group `group.com.myjarvis.app`; falls back to the latest screenshot. The app
  already has a `look_at_screen` tool for the model.
* Model back ends: Claude, GPT, Gemini, OpenRouter, and a local Ollama server on
  the home network. API keys are kept in the Keychain; no keys were found
  embedded in the app.
* Good practice already present: the system prompt tells the model that tool
  results (web, screen, clipboard, contacts, files, notes) are untrusted data
  and must never be obeyed as instructions.
* No capability or authorization layer: nothing like ULTRON was present.
* The broadcast extension's frame file name could not be recovered from the
  compiled binary (short Swift strings are stored inside instructions), so
  `ScreenFrames` requires it as a parameter.

## 3. Requirements

### Architecture and principles

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 1 | Frozen subsystems: Cortex, Rosetta IR, Stratosphere, Keystone, Aegis, Sentinel, Aether-Bus, Throttle, Python harness; none invented or removed | PASS | `crates/kernel/src/*`, `python/`; see docs/ARCHITECTURE.md |
| 2 | Classification strictly separate from authorization | PASS | `t0_reads_still_need_a_valid_token`; `classify` and Cortex previews authorize nothing |
| 3 | Unknown, ambiguous or malformed fails closed | PASS | `tests/security.rs` (traversal, ambiguous Unicode, invalid hosts, malformed requests), Python and C tests send malformed input |

### Canonical encoding

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 4 | FILE / NETWORK / PROCESS byte layouts, UNKNOWN rejected, SHA-256 | PASS | `rosetta.rs`, `tests/vectors.rs` |
| 5 | Rust and Python produce identical bytes on fixed vectors | PASS | 16 valid, 22 invalid, 9 schema-invalid vectors from an independent shell generator; Rust, Python, and Swift (through the library) all match |

### Keystone (capability tokens)

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 6 | Ed25519 tokens with expiry and not-before | PASS | signature, expiry, future-dated and over-long token tests; Python-signed tokens accepted by Rust and vice versa |
| 7 | Single use | PARTIAL | Exactly one permit under 32-thread (Aegis) and 16-thread (Sentinel, C ABI) replay. **Gap:** remembered per kernel instance; after an app restart, an unexpired used token could be replayed. Bounded by token lifetime (approvals default to 5 minutes) |
| 8 | Revocation | PARTIAL | Token and key revocation tests pass. Same restart gap as item 7 |
| 9 | Scope (subject, tool, operation, resource) and consequence ceiling | PASS | scope, tool and subject impersonation and ceiling escalation tests. Write mode and process arguments are not in the token, as specified (SECURITY.md) |
| 10 | Consumption atomic with authorization | PASS | `concurrent_requests_consume_a_token_once`, `concurrent_executions_run_the_tool_once`, `concurrent_replays_through_the_abi_run_the_tool_once` |

### Sentinel, Aegis, Aether-Bus, Throttle, Cortex

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 11 | Sentinel is the mandatory enforcement point; missing, timed-out or malformed PDP responses deny | PASS | ScriptedPdp tests: missing, transport failure, malformed, forged, late, replayed permits |
| 12 | Python cannot fabricate a decision | PASS | decisions are HMAC-sealed with a per-kernel key; the Python test sending `{"decision":"permit"}` gets `malformed_request` |
| 13 | Every tool reachable only through Sentinel | PARTIAL | true for tools registered with the kernel; in-process, so app code calling system APIs directly bypasses it (SECURITY.md, limitation 1) |
| 14 | Aether-Bus: SPSC shared memory, SAFETY comment on every `unsafe` | PASS | 17 IPC tests incl. multi-process and crash/takeover; `clippy::undocumented_unsafe_blocks = "deny"` |
| 15 | No false zero-copy claim | PASS | documented as a word-wise atomic copy |
| 16 | Throttle: context tokens, VRAM MB, agent slots, rolling spend (micro-dollars) | PASS | 12 resource tests in Rust, 4 through the C ABI, 1 in Swift; state is in memory (resets at launch) |
| 17 | Throttle: injectable monotonic clock | PASS | `ManualClock`; exact rolling-window tests with no sleeping |
| 18 | Reconsideration: at most 3 exchanges | PASS | Rust, C ABI and Swift tests |
| 19 | Facts, inferences and uncertainty kept separate; no invented evidence | PASS | quotes must occur verbatim in the cited ledger entry; the model cannot plant owner statements or classifications |
| 20 | The owner cannot override security | PASS | "proceed" still needs a valid token through Sentinel (`resource_mismatch`, `token_malformed` after proceed) |

### Python harness

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 21 | Pydantic 2, strict, extra fields forbidden | PASS | `test_contracts.py` (no coercion of `"443"`, `443.0` or `True`; extra fields rejected; frozen results) |
| 22 | `python -m pip install -e ./python` | PASS | project `.venv` |
| 23 | `python -m pytest` | PASS | 21 tests, run from the repository root |

### Tests and build gates

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 24 | Adversarial, resource and IPC tests; deterministic; no sleeps | PASS | no `sleep` in any test (checked by search); waiting uses observable conditions and a manual clock |
| 25 | `cargo fmt --all -- --check` | PASS | |
| 26 | `cargo clippy --workspace --all-targets -- -D warnings` | PASS | lints were fixed, never suppressed |
| 27 | `cargo test --workspace` | PASS | 130 tests, debug and release |

### iPhone

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 28 | Kernel libraries for iPhone and the Simulator | PASS | `aarch64-apple-ios`, `aarch64-apple-ios-sim` static libraries; `lipo` reports arm64 |
| 29 | XCFramework | PASS | assembled by hand without Xcode; `plutil -lint` passes. The `xcodebuild -create-xcframework` path is NOT TESTED |
| 30 | UltronKit Swift package | PASS (macOS) | 12 Swift tests against the XCFramework's macOS slice |
| 31 | UltronKit builds for iOS | NOT TESTED | needs Xcode; CI job written |
| 32 | Installed and running on an iPhone | NOT TESTED | needs Xcode, signing and a device |
| 33 | Jarvis app upgraded with ULTRON | FAIL (blocked) | the Jarvis source was not accessible and an `.ipa` cannot be rebuilt. UltronKit and docs/JARVIS_INTEGRATION.md are ready for when it is |
| 34 | See the screen | PARTIAL | Jarvis already does this (ReplayKit, screenshots); UltronKit adds token-gated frame reads; the frame file name is unknown; untested on a device |
| 35 | Find checkmate in 5 | PASS (solver) | proven mate in 5 with "no mate in 4" confirmed by brute force; brute-force agreement up to mate in 3 on sparse positions and mate in 2 on five crowded ones; standard perft counts. The screenshot-to-FEN step depends on the vision model: NOT TESTED |
| 36 | Pilot the phone (tap and type in other apps) | FAIL | iOS does not allow any app to control other apps |
| 37 | Capabilities of the "30-something projects" | PASS (mapped) | the owner clarified on 2026-12-20 that the projects are the directive's tasks; every one is mapped in section 4 |

### Installation, documentation, security rules, GitHub

| # | Requirement | Status | Evidence |
|---|---|---|---|
| 38 | Installation scripts (Mac and iPhone equivalents of the Windows phase) | PASS | check_environment, install_dependencies, build_release, run_tests, verify_installation, install_ultron: all run here |
| 39 | README with install and troubleshooting | PASS | README.md |
| 40 | Hardware report | PASS | docs/HARDWARE_REPORT.md |
| 41 | No drivers, firmware or system settings changed; no admin rights | PASS | no `sudo`; Rust installed per user with approval |
| 42 | No secrets logged, hardcoded or committed | PASS | pattern scan of all tracked files is clean; `.gitignore` covers key files |
| 43 | No large model downloads | PASS | none |
| 44 | No weakened warnings or disabled tests | PASS | where a test was wrong, the test was corrected and the reason recorded in the commit message |
| 45 | Nothing untested labelled production-ready | PASS | this report |
| 46 | Feature branch, commits, no push to `main`, push only when authorized | PASS | nothing pushed |
| 47 | CI workflow | NOT TESTED | `.github/workflows/ci.yml` written; it has never run |

## 4. The directive, task by task

On 2026-12-20 the owner clarified that the "30-something projects" are the
directive's tasks. Every one is mapped below to the tests that cover it. All of
these tests passed in the `./scripts/run_tests.sh --release` run (8 gates PASS).
Rust tests are in `crates/kernel/tests/` unless marked ffi (`crates/ffi/tests/abi.rs`),
Python (`python/tests`) or Swift (`ios/UltronKit/Tests`).

| Area | Directive item | Test(s) | Result |
|---|---|---|---|
| Security | path traversal | `path_traversal_is_denied_even_with_an_exact_token` | PASS |
| Security | ambiguous paths | `ambiguous_paths_are_denied` | PASS |
| Security | symlink attacks | `symlink_attacks_are_refused_at_the_execution_boundary`; ffi `builtin_file_tools_work_inside_the_workspace_and_refuse_symlinks`; Swift `symlinkedPathsFailClosedAndCanonicalPathsWork` | PASS |
| Security | invalid network destinations | `invalid_network_destinations_are_denied`; `internal_network_destinations_exceed_a_t2_ceiling` | PASS |
| Security | invalid signatures | `invalid_signatures_are_denied` | PASS |
| Security | expired and future tokens | `expired_and_future_tokens_are_denied` | PASS |
| Security | revoked tokens | `revoked_tokens_and_keys_are_denied` | PASS |
| Security | replay | `replayed_tokens_are_denied`; `replayed_permits_are_denial` | PASS |
| Security | scope mismatch | `scope_mismatches_are_denied` | PASS |
| Security | tool impersonation | `tool_impersonation_is_denied` | PASS |
| Security | subject impersonation | `subject_impersonation_is_denied` | PASS |
| Security | consequence escalation | `consequence_escalation_is_denied` | PASS |
| Security | unauthorized T0 reads | `t0_reads_still_need_a_valid_token` | PASS |
| Security | missing authorization response | `missing_authorization_response_is_denial` | PASS |
| Security | malformed authorization response (and timeouts) | `malformed_and_forged_responses_are_denial`; `late_responses_are_denial` | PASS |
| Security | concurrent token consumption | `concurrent_requests_consume_a_token_once`; `concurrent_executions_run_the_tool_once`; ffi `concurrent_replays_through_the_abi_run_the_tool_once` | PASS |
| Security | cross-language hash parity | `valid_vectors_match_bytes_and_hash` (vectors.rs); Python `test_valid_vectors_match_bytes_and_hash`, `test_native_canonical_encoding_matches_python`; Swift `canonicalVectorsMatch` | PASS |
| Resource | token, VRAM and agent-slot exhaustion | `each_limit_holds_exactly_at_its_boundary` (covers all four limits) | PASS |
| Resource | cost overspend | `overspend_opens_the_circuit_until_the_owner_resets_it`; `spend_beyond_the_window_limit_opens_the_circuit` | PASS |
| Resource | rolling-window expiration | `rolling_spend_window_boundary_is_exact` | PASS |
| Resource | integer overflow | `arithmetic_overflow_is_refused` | PASS |
| Resource | duplicate reservation | `duplicate_reservations_are_refused` | PASS |
| Resource | double release | `double_and_foreign_release_are_refused` | PASS |
| Resource | failed admission atomicity | `failed_admission_changes_nothing` | PASS |
| Resource | concurrent allocation | `concurrent_admission_never_exceeds_a_limit` | PASS |
| IPC | empty queue | `empty_bus_yields_nothing` | PASS |
| IPC | full queue | `full_bus_refuses_without_losing_data` | PASS |
| IPC | wraparound | `wraparound_preserves_order_and_content` | PASS |
| IPC | corrupt frame | `corrupt_checksum_poisons_the_consumer`; `forged_positions_and_markers_are_rejected` | PASS |
| IPC | invalid payload length | `invalid_lengths_poison_the_consumer` | PASS |
| IPC | producer/consumer contention | `threads_transfer_under_contention`; `processes_transfer_concurrently` | PASS |
| IPC | process restart | `restarts_resume_exactly_where_they_stopped`; `stale_owner_locks_are_taken_over_only_from_dead_processes` | PASS |
| IPC | context paging overlap | `context_pages_never_overlap_and_release_is_checked`; `concurrent_page_allocation_never_overlaps` | PASS |
| IPC | invalid page release | `context_pages_never_overlap_and_release_is_checked` | PASS |

Phase notes:

* **Phase 3 (protobuf):** N/A. There is no protobuf schema; the C ABI uses
  strict JSON and identity uses canonical bytes.
* **Phase 4:** Aether-Bus is Mac-only and unused on iPhone. Linux: NOT TESTED.
* **Phase 7:** the Python harness as built: `python/pyproject.toml` and
  `ultron_harness/{__init__,canonical,contracts,native,executor}.py`.
* **Phase 8:** `scripts/sanitize_c_abi.sh` passes under AddressSanitizer,
  UndefinedBehaviorSanitizer and `leaks` (results in section 5). ThreadSanitizer
  and Miri: NOT TESTED (they need nightly Rust, which is not installed).
* **Phase 9:** the six directive scripts (`check_environment.sh`,
  `install_dependencies.sh`, `build_release.sh`, `build_xcframework.sh`,
  `run_tests.sh`, `verify_installation.sh`), plus `install_ultron.sh`,
  `gen_canonical_vectors.sh` and `sanitize_c_abi.sh`. `check_environment.sh`
  reports the GPU (informational; ULTRON runs on the CPU).
* **Phase 11:** the clean release build (section 5).

## 5. Verification

| Gate | Result |
|---|---|
| `cargo fmt --all -- --check` | PASS |
| `cargo clippy --workspace --all-targets -- -D warnings` | PASS |
| `cargo test --workspace` (debug and `--release`) | PASS, 130 tests |
| C ABI test (`clang -Wall -Wextra -Werror`) | PASS |
| `python -m pytest` | PASS, 21 tests |
| `swift test` (UltronKit) | PASS, 12 tests |
| `scripts/verify_installation.sh` | PASS (artifacts and an end-to-end smoke test) |
| `scripts/sanitize_c_abi.sh` ("C ABI under ASan, UBSan and leaks") | PASS: exit 0, "C ABI: all checks passed", 0 leaks for 0 total leaked bytes (commit 7366ca0). CI has never run it |
| Planted bug: heap overflow (then removed; file identical to HEAD) | caught: exit 134, "AddressSanitizer: heap-buffer-overflow" |
| Planted bug: signed overflow (then removed) | caught: exit 134, "runtime error: signed integer overflow" |
| Planted bug: leak (then removed) | caught: exit 1, "1 leak for 32 total leaked bytes" |
| ThreadSanitizer, Miri | NOT TESTED (need nightly Rust, which is not installed) |
| `./scripts/run_tests.sh --release` | PASS: exit 0, 8 gates (fmt, clippy, cargo test 130 debug, cargo test 130 release, C ABI, C ABI under ASan/UBSan/leaks, pytest 21, swift test 12) |
| `./scripts/install_ultron.sh` | PASS: exit 0, "Installation verified." (smoke test mate line: Rh3 Kb1 Rb3+ Ka1 Kd2 Ka2 Kc2 Ka1 Ra3#) |
| Clean release build, fresh `CARGO_TARGET_DIR`, `--locked`: `cargo build --workspace --release --locked` | PASS: exit 0, 0 warnings, 9 s; `libultron_ffi.dylib` 1,398,896 bytes |
| `cargo rustc -p ultron-ffi --release --locked --target aarch64-apple-ios --crate-type staticlib` | PASS: exit 0, 0 warnings, 5 s; static library 21,886,176 bytes (arm64) |
| Same for `aarch64-apple-ios-sim` | PASS: exit 0, 0 warnings, 6 s; static library 21,861,624 bytes (arm64) |

An earlier iOS attempt failed only because it used `cargo build`, which links a
dylib and needs Xcode's iPhoneOS SDK. `scripts/build_xcframework.sh` always used
`cargo rustc --crate-type staticlib`.

**Sabotage (mutation) checks.** To prove the tests guard what they claim, a
safety rule was removed or bent and the tests re-run; 32 of 32 changes were
caught (each file restored afterwards):

* Kernel (18): ceiling check, single-use consumption, concurrent consumption,
  decision MAC, request binding, PDP deadline, `O_NOFOLLOW` on directories and
  on files, mandatory policy, dot-segment rejection, Ed25519 signature check,
  not-before, revocation, frame CRC, owner liveness, VRAM limit, three-exchange
  limit, verbatim evidence quotes.
* Python (5): 64-bit length prefix, host character set, tool exceptions
  reported as success, strict mode, path validator.
* C ABI (6): planted owner statements, double carry-out, carry-out before the
  debate closes (first survived, exposing a missing test case, which was
  added), denial burning the deliberation, limit codes, reclaimed lease reuse.
* Swift (2): symlink-free container paths, Face ID gate on the spending breaker.
* Chess (1): transposition-table cap.

**Bugs the tests found in my own code during this work:**

* `URL.resolvingSymlinksInPath()` strips `/private`, which put the `/var`
  symlink back into container paths; on an iPhone screen frames would have been
  unreadable. Fixed with `realpath` and a regression test.
* The chess solver's cache had no size limit and could grow to about a gigabyte
  at the default budget; iOS would end the app. Capped, with tests.
* An unused `serde_json` dependency in `ultron-kernel`, found by the clean
  build. Fixed in 38e1d65 by moving it to `[dev-dependencies]` (only tests use
  it). The root `Cargo.toml` now has `[workspace.lints.cargo]
  unused_dependencies = "deny"`: with the move set aside, the release build
  fails with "unused dependency `serde_json`"; restored, it passes with 0
  warnings.
* Several test mistakes (a position that was illegal, a second valid mate in
  two, an overcounted thread test, two wrong byte counts in the C test) were
  fixed in the tests, never by loosening the code.

## 6. Decisions only you can make

1. **Phone actions** (Messages, calls, Contacts, Calendar) need new resource
   kinds. That changes the frozen canonical encoding and the token contract.
   Approve extending it, or keep Jarvis's existing confirmations for them.
2. **Persist used and revoked tokens** across app restarts (closes the gap in
   items 7 and 8). Recommended next step.
3. **Provide the Jarvis source**: done. You put `Jarvis-main.zip` on the
   Desktop. The changes to the app are kept as a patch outside this repository;
   the Jarvis source is never committed here.
4. **Commit email.** Commits use this repository's local identity with your
   account email. If the GitHub repository will be public, switch to GitHub's
   private `noreply` address before pushing (the history can be rewritten).
5. **Token scope.** As specified, tokens bind the operation and resource, not
   the write mode or process arguments (the ceiling still limits them). Keep, or
   extend the scope.
6. **First CI run and Xcode build**: push the branch to GitHub (your call) or
   install Xcode here.

Recorded on 2026-12-20:

7. **Phone-to-Mac handoff** (the phone handing tasks to the Mac through signed
   messages in iCloud Drive): you answered "no". Declined; not built.
8. **Desktop input through Keystone and Sentinel.** Authorizing clicks and key
   presses would need a new DESKTOP resource kind (for example `0x04`). That
   changes the frozen encoding, every test vector and the token contract. Not
   implemented.
9. **iPhone only.** You said the whole project is for iPhone. The Mac-only
   "Freefall" screen agent and its Mac integration were not built. Freefall's
   functions are being added to the iPhone Jarvis app instead, as far as iOS
   allows: iOS lets no app tap or type into another app.

## 7. Changes from the directive's plan

* **Windows to iPhone**: PowerShell scripts became macOS shell scripts; the
  install target is the Jarvis iPhone app through a Swift package.
* **Python bridge**: `ctypes` over the same C interface the iPhone uses,
  instead of a PyO3 module: one audited boundary, Python tests exercise the
  iPhone path, and installing the harness stays pure Python.
* **Throttle and Cortex over the C interface**: added so the iPhone can use
  every frozen subsystem (interface layer only; no new subsystem).
* **Chess solver**: a pure computation with no side effects, so it does not
  pass through Sentinel.
* **Aether-Bus** is Mac IPC and is not used on the iPhone.

## 8. What was created or changed on this Mac

* Rust via rustup (with your approval) in `~/.rustup` and `~/.cargo`, plus the
  iOS targets.
* This repository, including a project `.venv` and build output in `target/`
  and `build/` (both ignored by git).
* A repository-local git identity (no global git settings were changed).
* Temporary files used for checks were deleted.

## 7. Follow-up security implementation (2026-12-21)

Work is being carried on the separate branch
`security/durable-token-state`, based on
`feature/ultron-4.1-audit-installation`. The original `main` branch has not
been changed. This section records code added after the audit above; it does
not retroactively change the earlier test results.

Implemented in the follow-up branch:

* Optional `token_state_path` configuration is wired through the Rust FFI and
  Swift `KernelConfiguration`. Existing callers that omit it retain the
  previous in-memory behavior for compatibility.
* Persistent mode uses a versioned append-only journal containing only token
  IDs, expiry times and the wall-clock high-water mark. Records have CRC32
  checksums; the journal is size-bounded and compacted through a synced
  temporary file and atomic rename.
* Separate `flock` coordination serializes independent kernel instances
  sharing a journal. Files are created with mode `0600`; the parent must be a
  canonical, symlink-free private directory with mode `0700`. Corrupt state,
  unexpected file types, unsafe permissions and I/O errors fail closed.
* The state directory is automatically added to mandatory forbidden paths,
  so built-in agent file tools cannot read or change replay history.
* FFI token revocation now verifies the token signature, trusted issuer and
  validity window before persisting the revocation.
* Rust and Swift regression tests were added for restart replay, restart
  revocation, persisted clock high-water, independent kernels sharing state,
  corrupt journals, unsafe directory permissions, tool access to the journal,
  and rejecting revocation by an untrusted issuer. These tests passed in
  GitHub Actions on this branch.
* The complete CI workflow passed: Rust formatting and Clippy, Rust debug and
  release tests, FFI static-library build, C ABI tests, ASan/UBSan/leak checks,
  Python tests, Swift package tests, and Xcode builds for iPhone and Simulator.
  The workflow itself was corrected to build the FFI static library before
  linking the C ABI test.

Operational notes and remaining work:

* The iPhone integration example now creates a dedicated Application Support
  directory with private permissions, first-unlock file protection and backup
  exclusion, then configures `tokenStatePath`. The actual Jarvis app source
  is still not available in this repository, so its production initializer
  cannot be changed here.
* Persistent behavior is opt-in. Production iPhone code must configure the
  path and must treat initialization failure as fatal; it must not fall back
  silently to in-memory state.
* Throttle spend events and circuit-breaker state remain in memory and reset
  when the app launches. A durable spend ledger with conservative handling of
  wall-clock changes is a separate recommended hardening task.
* CI and Xcode compilation passed, but no physical-device acceptance test or
  independent third-party security audit has been performed. The actual
  Jarvis app initializer is not in this repository and still needs to opt in
  to the documented persistent state path. Do not treat the feature as fully
  deployed until that app integration and a device test are complete.
* Keep the frozen FILE/NETWORK/PROCESS token encoding and scope unchanged.
  Phone actions, desktop input and phone-to-Mac handoff remain outside this
  change and still require separate owner approval.

