# ULTRON AI 4.1 for Jarvis (iPhone)

ULTRON is the safety kernel for the Jarvis iPhone assistant. The language
model can *propose* anything; ULTRON decides what actually runs:

* **Nothing happens without your approval.** Every action needs a one-time
  token that you sign with Face ID. The token covers one exact action ("delete
  this file", "connect to this server") for a few minutes, and can be used once.
* **Unknown or ambiguous means no.** Odd paths, unknown action types, broken
  requests, a late or missing decision: all are refused.
* **Jarvis can push back.** Before a risky action, Jarvis may challenge you up
  to three times, quoting only evidence it actually has. You decide; and even
  "go ahead" still has to pass the safety check.
* **Spending has a hard cap.** Model calls reserve their cost first; going over
  the cap stops further calls until you unlock them with Face ID.
* **"Find checkmate in 5"**: a built-in chess solver proves forced mates
  (or proves there are none) for a position read off your screen.

The kernel is written in Rust and runs inside the app. Swift (iPhone) and
Python (Mac development) use it through one C interface.

> **Status, honestly.** Everything below the iPhone app itself is built and
> tested on this Mac (Rust, C, Python and Swift test suites, 32 deliberate
> sabotage checks that the tests caught). Not yet done: building inside Xcode,
> running on an iPhone, and wiring it into the Jarvis app, because the Jarvis
> source code was not available here (only the compiled `.ipa`, which cannot
> be rebuilt). See [docs/AUDIT_REPORT.md](docs/AUDIT_REPORT.md) for the item-by-item
> PASS / PARTIAL / FAIL / NOT TESTED list.

## What iPhone allows (and what it does not)

| You asked for | On iPhone |
|---|---|
| See my screen | Yes: Jarvis's "Jarvis Screen" broadcast (ReplayKit) shares live frames; otherwise your latest screenshot. The app already has a `look_at_screen` tool. |
| Answer questions about it / find mate in 5 | Yes: a vision model reads the board as FEN, then ULTRON's solver searches for a forced mate. |
| Pilot the phone (tap and type in other apps) | **No.** iOS does not let any App Store or sideloaded app control other apps. Jarvis can act through Shortcuts / App Intents and its own tools instead. |
| Every task in the directive | Mapped one by one in [docs/AUDIT_REPORT.md](docs/AUDIT_REPORT.md) section 4. |
| Pilot other apps | Not possible on iPhone, because iOS lets no app tap or type into another app. |
| Xcode, a real iPhone, CI | Not run yet: Xcode, a real iPhone and CI have not been run. |

## Quick start (on this Mac)

```bash
./scripts/install_ultron.sh
```

That runs, in order: `install_dependencies.sh` (Rust targets and a project
`.venv`, no `sudo`), `check_environment.sh`, `build_release.sh`,
`run_tests.sh` and `verify_installation.sh`. Each one can also be run on its own.

Requirements: macOS on Apple silicon, Apple Command Line Tools
(`xcode-select --install`), Rust 1.85 or newer via [rustup](https://rustup.rs),
Python 3.9 or newer. Xcode is needed only to build the app and install it on
an iPhone.

### Install Rust

The scripts never install Rust themselves. If it is missing:

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

Then open a new terminal and run `./scripts/install_dependencies.sh`.

## Install on iPhone

You need: Xcode (App Store), the Jarvis **source** project, an Apple ID, and a
USB cable.

1. On the Mac: `./scripts/install_ultron.sh`. This builds
   `ios/UltronKit/UltronFFI.xcframework`, with libraries for iPhone, the
   iPhone Simulator and the Mac.
2. Open the Jarvis project in Xcode.
3. **File > Add Package Dependencies… > Add Local…** and choose `ios/UltronKit`.
4. Select the Jarvis app target > **General > Frameworks, Libraries, and
   Embedded Content** > add **UltronKit**.
5. **Signing & Capabilities**: choose your Team. Keep **App Groups**
   (`group.com.myjarvis.app`) on both the app and the `JarvisBroadcast`
   extension. If the bundle ID or group is taken, use your own (for example
   `com.yourname.jarvis` and `group.com.yourname.jarvis`) on both targets,
   and pass the same group to `ScreenFrames.shared(appGroup:)`.
6. On the iPhone: **Settings > Privacy & Security > Developer Mode > On**
   (the phone restarts). With a free Apple ID, also trust your certificate under
   **Settings > General > VPN & Device Management** after the first install.
7. Connect the iPhone, pick it as the run destination, press **Run**.

Then wire ULTRON into Jarvis's tools: [docs/JARVIS_INTEGRATION.md](docs/JARVIS_INTEGRATION.md)
has the code for each piece (owner key, kernel, tools, chess, screen, spend
cap, push-back).

## Jarvis iPhone app

A patch for the Jarvis app (`jarvis-ultron.patch`) adds ULTRON and several
features to it. The app is shown on the phone as **Alfred**.

### What the patch adds

* A unicorn-llama creature and a pastel palette.
* More voices: iPhone voices sorted by quality, Personal Voice, and cloud
  voices from OpenAI, Gemini, ElevenLabs and Bland AI.
* "Find checkmate" from what is on the screen.
* The screen pilot: Jarvis speaks one step at a time. It cannot tap or type in
  other apps.
* A spending limit. You enter the prices yourself.
* Face ID owner approval, checked by the ULTRON kernel.
* Siri and Shortcuts entry points **[unverified]**.

### How to use it

1. In the Jarvis repository, run `git apply jarvis-ultron.patch`.
2. Put this repository at `ULTRON/` as a git submodule:
   `git submodule add <your jarvis-ultron repository URL> ULTRON`
3. Push. The GitHub workflow builds `UltronFFI.xcframework` with Rust, then
   builds the IPA.

Step-by-step GitHub instructions, including a private ULTRON repository, are
in [docs/GITHUB_TRANSFER.md](docs/GITHUB_TRANSFER.md). Details, settings and
troubleshooting are in [docs/IPHONE_GUIDE.md](docs/IPHONE_GUIDE.md). The code-level wiring is in
[docs/JARVIS_INTEGRATION.md](docs/JARVIS_INTEGRATION.md).

### Status

* The Swift code was type-checked for Mac Catalyst without Xcode. SwiftUI's
  `@State` macro was replaced in a throwaway copy to make that possible.
* The UltronKit unit tests pass on macOS.
* Nothing has run on an iPhone or in a simulator.
* No live calls were made to any AI or voice provider.

## A taste of the Swift API

```swift
import UltronKit

let kernel = try UltronKernel(configuration: KernelConfiguration(
    workspaceRoots: [canonicalFilePath(documentsURL)!],
    trustedOwnerKeys: [ownerPublicKeyHex],
    builtinFileTools: true))

// The model wants to save a memo. You approve with Face ID; the token covers
// exactly this one write, once, for five minutes.
let save = Action.fileWrite(path: memoPath, mode: .createNew)
let token = try OwnerApproval(seeds: KeychainSeedProvider())
    .approve([ApprovalItem(tool: "files.write", action: save, ceiling: .t1)],
             reason: "Save your memo")[0]
try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "files.write",
                                  action: save, token: token),
                   input: Data(memo.utf8))

// "Jarvis, find checkmate in 5": FEN from the vision model, then a proof.
let result = try ChessVision.solve(modelReply: fenFromVisionModel, maxMoves: 5)
speak(result.spoken)   // "Forced mate in 5: Rh3 Kb1 Rb3+ Ka1 Kd2 Ka2 Kc2 Ka1 Ra3#."
```

## Tests and build gates

```bash
./scripts/run_tests.sh            # every gate, PASS/FAIL table
./scripts/run_tests.sh --release  # also optimized Rust tests
```

| Gate | Command |
|---|---|
| Format | `cargo fmt --all -- --check` |
| Lints (warnings are errors) | `cargo clippy --workspace --all-targets -- -D warnings` |
| Rust tests (130) | `cargo test --workspace` |
| C interface | `scripts/run_tests.sh` builds and runs `crates/ffi/tests/c/abi_test.c` |
| C ABI under ASan, UBSan and leaks | `scripts/sanitize_c_abi.sh` (also run by `scripts/run_tests.sh`) |
| Python harness | `python -m pip install -e ./python` then `python -m pytest` (21 tests) |
| Swift package | `cd ios/UltronKit && swift test` (12 tests, needs the XCFramework) |

A gate whose tool is missing counts as a failure. CI (`.github/workflows/ci.yml`)
runs the same gates on GitHub's macOS runners, plus Xcode builds of UltronKit
for iPhone and the Simulator.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `NativeKernelUnavailable` (Python) | The Rust library is not built. Run `cargo build -p ultron-ffi`, or set `ULTRON_KERNEL_LIB` to the `.dylib`. There is deliberately no Python fallback. |
| `no such module 'UltronFFI'` (Swift) | Build the binary first: `scripts/build_xcframework.sh`. |
| `symlink in path refused` | A path goes through a symlink. On Apple systems `/var` and `/tmp` are symlinks into `/private`. Pass `canonicalFilePath(url)` for workspace roots and container paths. Do not use `URL.resolvingSymlinksInPath()`: it strips `/private`. |
| `token_already_used` | Tokens work once. Ask for a fresh approval. |
| `token_expired` / `token_not_yet_valid` | Check the phone's date and time. Tokens last at most an hour (approvals default to 5 minutes). |
| `token_unknown_key` | The kernel's `trustedOwnerKeys` must contain the public key of the seed that signed the token. |
| `consequence_exceeds_ceiling` | The action is riskier than the approval allowed (for example a T2 delete with a T1 token). Approve with the tier `kernel.classify(action)` reports. |
| `unclassifiable` / `malformed_request` | The path or request is ambiguous or broken (`..`, control characters, unknown fields). Fix the request; this is never overridable. |
| `mandatory_restriction` | The path is under a forbidden prefix, or it is process execution (always off on iPhone). |
| `limitExceeded(reason: "circuit_open")` | Spending went over the cap. Review it, then `throttle.resetCircuit(owner:)` (Face ID). |
| `ld: warning: search path … not found` | Harmless with only the Command Line Tools installed. |
| Xcode: "Failed to register bundle identifier" | Use your own bundle ID and App Group (step 5 above). |
| Screen sharing says "app group missing" | The App Group capability is missing on the app or the extension. Jarvis falls back to screenshots. |

## Repository layout

```
crates/kernel/      ULTRON kernel (Rust): Rosetta, Stratosphere, Keystone, Aegis,
                    Sentinel, Cortex, Throttle, Aether-Bus
crates/chess/       Legal-move generator and forced-mate solver (no unsafe code)
crates/ffi/         C ABI (include/ultron.h) for Swift and Python
python/             ultron_harness: strict Pydantic contracts + ctypes bridge;
                    executor.py holds the Kernel class
ios/UltronKit/      Swift package for the Jarvis app (uses UltronFFI.xcframework)
testvectors/        Canonical-encoding vectors, generated independently
scripts/            Install, build, test and verify scripts
docs/               Architecture, audit report, hardware report, Jarvis guide
SECURITY.md         Threat model, guarantees and known limitations
```

## Putting this on GitHub

The work is on the branch `feature/ultron-4.1-audit-installation`, not on
`main`, and has not been pushed anywhere. To publish it to a repository you
created:

```bash
git remote add origin https://github.com/YOUR-NAME/YOUR-REPO.git
```

```bash
git push -u origin feature/ultron-4.1-audit-installation
```

Commits are signed with this repository's local git identity (`git config
user.email`). Change it before pushing if you prefer GitHub's private
`…@users.noreply.github.com` address.
