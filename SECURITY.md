# Security model

## Who is trusted with what

| Party | Trusted to | Not trusted to |
|---|---|---|
| **Owner** (you) | Approve actions by signing tokens with the owner key (Face ID on iPhone) | — |
| **ULTRON kernel** (Rust, in the app process) | Classify, decide and enforce | — |
| **Language model / agent** | Propose actions and write concerns | Authorize anything, hold the key, write evidence |
| **Tools** (code the app registers) | Do exactly the action in their invocation | Be reachable except through the kernel (see Limitations) |
| **Python harness** | Build typed requests, run tests | Fabricate decisions or tokens (it has neither key) |

## What the kernel guarantees

Each item is pinned by tests; the deliberate-sabotage (mutation) checks listed
in [docs/AUDIT_REPORT.md](docs/AUDIT_REPORT.md) show the tests fail when the
guarantee is removed.

1. **A tool runs only after a permit, and a permit needs a token.** Aegis
   verifies the token's Ed25519 signature (`verify_strict`, domain-separated),
   that its key is trusted and not revoked, its time window (not before /
   expires, at most the configured lifetime), and that its scope matches the
   request exactly: subject, tool, operation, the SHA-256 of the canonical
   resource, and a consequence ceiling at or above the action's tier. Every
   action needs a token, T0 workspace reads included: a tier is a
   classification, never a permission.
2. **Single use is atomic with authorization.** Verification and consumption
   happen under one lock; concurrent replays of one token yield exactly one
   permit. When `token_state_path` is configured, consumption and revocation
   are committed to a locked, checksummed journal before success is returned;
   replay protection and the wall-clock high-water mark survive kernel and app
   restarts. The journal stores token IDs and expiry times only, never bearer
   tokens or signing keys. Revocation accepts only a trusted, signed, in-window
   token. The iPhone integration guide configures this persistent mode.
3. **Fail closed.** Unknown kinds, ambiguous paths (`.`/`..` segments,
   control characters, invalid UTF-8, over-long values), unknown JSON fields,
   type coercion, an unclassifiable action, a missing, late, malformed,
   forged or replayed decision: all are denials, never errors that let work
   through.
4. **Decisions cannot be forged.** Sentinel accepts only decisions sealed by
   Aegis with HMAC-SHA256 under a per-kernel session key, bound to the exact
   request bytes and request id, within the decision deadline. The Python
   harness and Swift code never see the key and have no way to submit a
   decision at all.
5. **Mandatory policy beats tokens.** Forbidden path prefixes and the
   process-execution switch (always off on iPhone) apply whatever a token says.
6. **No symlink tricks.** The built-in file tools open every path component
   with `openat(…, O_NOFOLLOW)` from `/`, so a symlink anywhere in the path,
   including one swapped in after authorization, is refused.
7. **The owner cannot override security by arguing.** Cortex's
   reconsideration protocol ends after at most three exchanges; verified facts
   must quote a ledger entry verbatim; inferences must cite ledger entries;
   the model cannot record "the owner said…" or a classification; and
   carrying out "proceed" still goes through Sentinel with a token.
8. **Spending is capped.** Throttle admission is all-or-nothing across four
   limits; actual spend above the reservation, or past the rolling window,
   opens a circuit breaker that only an owner action resets (Face ID in
   UltronKit). A restarted agent gets a new lease generation; stale leases
   cannot reserve.
9. **The C interface does not crash or leak authority.** No panic crosses it
   (every entry point runs under `catch_unwind`), null pointers are reported,
   output buffers are freed by the library, and owner seeds are copied into
   zeroizing memory and wiped after use on the Rust side.

## Known limitations

These are real and you should weigh them before relying on ULTRON.

1. **In-process enforcement.** Sentinel runs inside the Jarvis process. It
   protects a tool only if the tool is reachable *only* through the kernel.
   App code that calls `FileManager`, `URLSession` or Messages directly
   bypasses ULTRON. Keep tool implementations private to the kernel
   registration code and review new code for direct calls.
2. **Durability is opt-in at the configuration boundary.** If
   `token_state_path` is omitted, replay and revocation state remains in
   memory and an unexpired token can be replayed after a restart. The iPhone
   integration must configure the journal under a dedicated, canonical
   Application Support directory (mode `0700`); ULTRON creates files with
   mode `0600` and automatically forbids that directory to agent tools.
   Journal corruption or I/O failure denies authorization. Do not delete,
   replace or restore an older copy of the journal while tokens may remain
   valid.
3. **Phone actions have no resource kind yet.** The frozen canonical
   encoding has exactly three kinds: FILE, NETWORK and PROCESS. Sending a
   message, calling, or editing contacts and calendars cannot be expressed
   without extending it, and mapping them onto FILE or NETWORK would be
   misleading. Extending the encoding changes the cryptographic contract
   (every implementation and test vector) and needs the owner's sign-off.
4. **The owner seed passes through Swift memory.** The Secure Enclave
   supports only P-256 keys, not Ed25519, so the seed lives in the Keychain
   (this device only, biometry required) and is copied into Swift arrays while
   signing. Swift cannot guarantee those copies are wiped; the Rust copy is.
   Python's `generate_seed`/`issue_token` are for development and tests only.
5. **Throttle durability is opt-in.** If `spend_state_path` is omitted,
   the rolling spend window and circuit breaker reset on app launch. With the
   optional journal configured, settled spend, reservation IDs, pending
   reservations and breaker state survive restarts. It uses a canonical,
   mode-0700 parent directory, owner-only mode-0600 files, a process-local and
   OS-level exclusive lock, atomic replacement and corruption checks. Existing
   spend is conservatively held for a full window after restart; interrupted
   billable reservations are charged at their reserved amount and open the
   breaker for owner review. A failed settlement marks the reservation
   uncertain and prevents release from refunding it. This remains device-local
   state: reinstalling the app, erasing app data or changing the state path can
   reset the local ledger. Configure provider-side spending limits as the
   authoritative billing cap.
6. **Time comes from the device clock.** In persistent token-state mode,
   the highest wall-clock value observed is stored with the replay journal;
   the spend journal also retains its high-water mark. Without persistence,
   the token high-water mark is in memory. A clock set far into the future can
   still expire capability tokens early. For spend accounting, restarts
   conservatively rebase existing events rather than trusting a wall-clock
   jump to clear the budget.
7. **Aether-Bus is not zero-copy.** It copies frames word by word into a
   shared memory ring, and it is not used on iPhone.
8. **Tokens do not bind write modes or process arguments.** The token scope
   is (subject, tool, operation, resource, ceiling), as the directive
   specifies. The ceiling still limits them: overwriting or appending inside
   the workspace is T2, so a T1 token can only create a new file. Process
   execution is off on iPhone; on a Mac with it switched on, a token for an
   executable allows any arguments up to its ceiling.
9. **Not independently audited or device-accepted.** This code was
   written with AI assistance and has passed repository CI, including Rust
   debug/release tests, Clippy, C ABI and sanitizer checks, Python tests,
   Swift tests, and iPhone/Simulator Xcode builds. It has not received an
   independent third-party security audit or a physical-device acceptance
   test; the production Jarvis app must still configure persistent state.

## Operational recommendations

* Configure both `token_state_path` and `spend_state_path` under the
  same private, backup-excluded Application Support/ULTRON directory. Do not
  silently fall back to volatile state if either initialization fails.
  Keep one `UltronThrottle` instance alive; a second live instance using the
  same journal is rejected.
* Use UltronKit's `PreparedAction` and `ActionConsentSheet` for app-facing
  consent. Preparation is preview-only; T0 file reads use a separate read
  consent path; writes, deletes, network and process actions need an explicit
  Execute choice followed by Keychain owner authentication. Show the exact
  target, operation, tier and policy reasons. Never expose owner seeds, raw
  token issuance, or low-level `UltronKernel.execute` to the model.
* Release a spend reservation only when the app can prove the provider never
  received the request. For timeouts or lost responses, settle at a conservative
  upper-bound estimate. Never release after a settlement-storage failure;
  the reservation is marked uncertain and the breaker fails closed.
* Apply provider-side spend caps as well. Local files cannot enforce an
  authoritative billing ceiling after reinstall, data erasure or a state-path
  change.
* Keep the ULTRON state directory separate from documents, App Group screen
  frames and agent workspaces. The kernel forbids it automatically, but the
  app should also avoid granting direct file access to that directory.
* Keep side-effecting tool implementations private behind Sentinel. A token
  cannot protect a tool that the app can call directly through
  `FileManager`, `URLSession`, or another system API.
* Treat persistent Throttle spend accounting as a separate security task.
  Its rolling-window events and open circuit breaker still reset at launch.
* Do not add Messages, Contacts, Calendar, desktop-input or phone-to-Mac
  resources by reusing FILE or NETWORK. New resource kinds change the signed
  canonical contract and require explicit owner approval.

## iPhone app

This covers the Jarvis iPhone app (shown as "Alfred"). Setup and use are in
[docs/IPHONE_GUIDE.md](docs/IPHONE_GUIDE.md).

1. **No control of other apps.** iOS lets no app tap or type in another app.
   The pilot only speaks steps, opens links and runs Shortcuts.
2. **Screenshots leave the phone.** Each pilot step and each chess request
   sends a screenshot to the AI provider the owner chose.
3. **API keys.** They stay in the Keychain and are never logged. The ElevenLabs
   and Bland AI keys are separate from the AI provider key.
4. **The owner key.**
   * It is an Ed25519 seed in the Keychain, on this device only.
   * Its public key is cached. The public key is not secret.
   * Each approval is one Face ID prompt for one single-use token that lasts
     120 seconds.
5. **What can be approved.** Only `https` links can be owner-approved through
   the kernel (a NETWORK resource on host and port). Other schemes, including
   Shortcuts links, cannot be approved through ULTRON yet, so high-risk steps
   that use them are refused **[unverified, under review]**.
6. **Spending.**
   * The owner enters the prices.
   * Each call reserves its worst-case cost before it is sent.
   * The ledger holds numbers only.
   * Reset needs Face ID.
7. **The pilot log** keeps lengths and decisions. It never keeps text, keys or
   images.

Known gaps in the iPhone app:

* Not tested on a device.
* Rust ThreadSanitizer and Miri have not been run (nightly Rust is not
  installed).
* The Bland AI voice and model pairing is unverified.
* Frame liveness on a static screen needs a check on a device.

## Handling secrets

* No secrets are stored in this repository (`.gitignore` excludes `*.key`,
  `*.seed`, `.env` and `.env.*` and `ultron-keys/`).
* Never log a seed or a token. Tokens are bearer capabilities until used.
* The owner's public key is not secret; the seed is.
* API keys for model providers stay in the Jarvis app's Keychain, as the
  existing app already does.

## Reporting a problem

This is a private project. Report security issues to the repository owner
directly, not in a public issue.
