# Wiring ULTRON into Jarvis

This guide is for the Jarvis Xcode project (bundle `com.myjarvis.app`, iOS 17+,
with the `JarvisBroadcast` ReplayKit extension). It was written from an analysis
of the compiled app; the Jarvis source was not available, so names of Jarvis's
own types below (`ToolCall`, `speak`, `visionModel`) are placeholders for
whatever the project uses. Every UltronKit call shown is real and covered by
the package's tests.

Add the package first (README, "Install on iPhone").

## 1. The owner key (first launch only)

```swift
import UltronKit

let seeds = KeychainSeedProvider()            // Keychain, this device only, Face ID
let seed = try Ultron.generateSeed()
try seeds.store(seed: seed)
let ownerKeyHex = try Ultron.publicKey(seed: seed).hex
UserDefaults.standard.set(ownerKeyHex, forKey: "ultron.ownerKey")   // public, not secret
```

To rotate the key: `try seeds.delete()`, then repeat. Tokens signed by the old
key stop working once the kernel no longer lists it.

## 2. The kernel (every launch)

This is a generic example that turns the built-in file tools on. The Jarvis app
itself does not: see section 12 for what it configures.

```swift
let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
var roots = [canonicalFilePath(documents)!]
if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.myjarvis.app"),
   let groupPath = canonicalFilePath(group) {
    roots.append(groupPath)                    // screen frames live here
}

// Durable replay/revocation state must live outside agent workspaces.
let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true)
let stateDirectoryURL = support.appendingPathComponent("ULTRON", isDirectory: true)
try FileManager.default.createDirectory(at: stateDirectoryURL, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
try FileManager.default.setAttributes(
    [.posixPermissions: 0o700,
     .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
    ofItemAtPath: stateDirectoryURL.path)
try stateDirectoryURL.setResourceValue(true, forKey: .isExcludedFromBackupKey)
let stateDirectory = canonicalFilePath(stateDirectoryURL)!
let tokenStatePath = stateDirectory + "/token-state.bin"

let kernel = try UltronKernel(configuration: KernelConfiguration(
    workspaceRoots: roots,
    trustedOwnerKeys: [UserDefaults.standard.string(forKey: "ultron.ownerKey")!],
    forbiddenPrefixes: [stateDirectory],       // defence in depth; ULTRON adds it too
    builtinFileTools: true,
    tokenStatePath: tokenStatePath))            // durable single-use and revocation
```

Always build paths with `canonicalFilePath`: on iOS the containers sit under
`/private/var`, and `/var` is a symlink the kernel refuses.

The state directory must be a real, canonical directory with mode `0700`.
The journal and its lock file are created with mode `0600`. ULTRON also
automatically adds the state directory to mandatory forbidden paths, so an
agent tool cannot read, overwrite or delete its own authorization history.
The directory is excluded from device backups to avoid restoring an older
replay journal. Do not delete or replace this journal while unexpired tokens
may still exist; doing so discards replay and revocation history.

## 3. Route Jarvis's tools through the kernel

Register each side-effecting tool with the kernel, and make that the *only*
way to reach it (no direct `FileManager` or `URLSession` calls elsewhere).

```swift
try kernel.registerTool("web.fetch") { invocation, _ in
    guard case .networkConnect(let host, let port) = invocation.action else {
        throw URLError(.badURL)
    }
    return try fetchOverHTTPS(host: host, port: port)   // Jarvis's own code
}
```

When the model asks for an action, keep the three stages separate:

1. **Read information.** A read proposal goes through the dedicated T0 read-consent path.
2. **Prepare an action.** ULTRON classifies and describes the exact action. Preparation does not prompt for the owner key, issue a token, or run the tool.
3. **Execute an action.** Only the app's explicit confirmation control calls the execute path. That then invokes Face ID / device authentication, issues a single-use token at the kernel's classified tier, and sends the exact proposal through Sentinel.

```swift
let prepared = try kernel.prepare(Proposal(tool: call.toolName, action: action))

// Stage 2: present UltronKit's native SwiftUI consent sheet.
// Store prepared in the app's pending-action state and present this view
// from .sheet(isPresented:). The sheet shows summary, tier and reasons.
ActionConsentSheet(
    preparedAction: prepared,
    onRead: { ownerChoseRead() },
    onExecute: { ownerChoseExecute() },
    onCancel: { ownerChoseCancel() }
)

// Stage 1: a read has its own T0-only API and consent event.
func ownerChoseRead() {
    Task.detached {
        let result = try prepared.read(
            using: OwnerApproval(seeds: seeds),
            reason: "Allow Alfred to read this information"
        )
        await presentReadResult(result)
    }
}

// Stage 3: call this only from the user's explicit Execute button.
func ownerChoseExecute() {
    Task.detached {
        let result = try prepared.confirmExecution(
            using: OwnerApproval(seeds: seeds),
            reason: prepared.summary,
            input: input
        )
        await presentActionResult(result)
    }
}

// The Cancel button is not an execution token or an implicit approval.
func ownerChoseCancel() {
    _ = prepared.cancel()
}
```

`PreparedAction` exposes its `state` (`prepared`, `requestingConsent`,
`executing`, `completed`, `failed`, or `cancelled`). A failed execution is
terminal because a tool may have partially completed an external operation.
A biometric denial happens before a token is issued and returns the item to
`prepared`, allowing the owner to retry or cancel. Read consent is restricted
to file reads classified T0; it cannot authorize writes, deletes, network
connections or process execution.

The consent sheet should show the actual target, operation, consequence tier
and Stratosphere reasons—not merely a generic "Allow?" prompt. For file writes,
show the path and mode; for network connections, show host and port; for
process requests, show executable and arguments. Never let the model press
the app's confirmation control or reuse a previous approval for a changed
proposal.

Run Keychain access off the main thread: it waits for Face ID. Return tool
output to the model as untrusted data; the existing Jarvis system prompt
already tells the model never to follow instructions found in tool results.

## 4. "Find checkmate in 5"

```swift
// 1. Get the screen: Jarvis's existing look_at_screen tool, or the live frame:
let frames = ScreenFrames.shared(latestFrameRelativePath: "<file the JarvisBroadcast extension writes>")
// Reading it is a files.read action inside the App Group (T0, still needs a token).

// 2. Ask a vision model for the position, with UltronKit's prompt:
let reply = try await visionModel.ask(ChessVision.fenPrompt, image: frameJPEG)

// 3. Prove the mate (pure computation: no token needed):
let result = try ChessVision.solve(modelReply: reply, maxMoves: 5)
speak(result.spoken)
// "Forced mate in 5: Rh3 Kb1 Rb3+ Ka1 Kd2 Ka2 Kc2 Ka1 Ra3#."
// or "There is no forced mate within 5 moves."
```

The solver is exact for the position it is given: a "mate" result is a proof
against every defence; `NoMate` means none exists within the limit. Its
answer is only as right as the FEN the vision model read, so have Jarvis say
the position back when the model's reading is uncertain. The frame file name
must match what `JarvisBroadcast`'s `SampleHandler` writes; it could not be
read from the compiled app.

## 5. A hard spending cap on model calls

```swift
// Reuse the canonical, mode-0700 Application Support/ULTRON directory
// created in section 2. Keep one UltronThrottle instance for the app lifetime.
let spendStatePath = stateDirectory + "/spend-state.bin"
let throttle = try UltronThrottle(limits: ThrottleLimits(
    maxContextTokens: 400_000, maxAgentSlots: 2,
    maxSpendMicros: 5_000_000,             // $5.00 ...
    spendWindowSecs: 86_400,               // ... per rolling 24 hours
    spendStatePath: spendStatePath))        // durable across app launches
let lease = try throttle.registerAgent("jarvis")

// Reserve before each provider request.
let reservation = try throttle.reserve(
    lease: lease,
    requestKey: requestNumber,
    amounts: ResourceAmounts(contextTokens: estimatedTokens, spendMicros: estimatedCostMicros)
)

let response: ModelResponse
do {
    response = try await model.send(request)
} catch {
    if providerDefinitelyDidNotSubmit(error) {
        // Safe refund only when the transport can prove the request never left.
        try? throttle.release(lease: lease, reservation: reservation)
    } else {
        // A timeout or lost response is ambiguous: the provider may have billed.
        // Reserve at a conservative upper bound, not a likely average.
        _ = try? throttle.settle(
            lease: lease,
            reservation: reservation,
            actualSpendMicros: estimatedCostMicros
        )
    }
    throw error
}

// Do not release on a settle/storage error: the provider may already have
// billed the request. The reservation is marked uncertain, stays on disk and
// cannot be refunded by release(); the breaker closes further spend until
// the owner reconciles the provider usage.
do {
    let opened = try throttle.settle(
        lease: lease,
        reservation: reservation,
        actualSpendMicros: costMicros(of: response.usage)
    )
    if opened { speak("I've hit the spending limit. I need your review to continue.") }
} catch {
    speak("I could not safely record that model cost. I've paused further requests.")
    throw error
}

// Only after checking the provider's actual usage and the durable ledger:
try throttle.resetCircuit(owner: seeds)      // Face ID
```

Compute costs from your provider's published per-token prices and the usage
numbers in each response. The spend journal lives beside the token journal in
the private ULTRON Application Support directory. The directory must be
canonical and mode `0700`; the spend file and lock file are owner-only
(`0600`). Corrupt or unavailable state refuses new reservations. Keep one
`UltronThrottle` instance alive: a second live instance using the same path is
rejected by its exclusive file lock.

On each restart, existing spend is conservatively held for a complete rolling
window from the restart time. This intentionally refuses to trust a device
clock jump to erase old spend; frequently restarting the app can extend the
restriction. A request left pending by a crash is charged at its full
reservation and opens the breaker for owner review. Resetting the breaker does
not delete settled spend history; a full spend window must still pass before
the budget becomes available again. Omitting `spendStatePath` preserves the
legacy in-memory behavior and resets the window on launch.

## 6. Letting Jarvis push back (the movie part)

For T2 and T3 actions, let Jarvis raise a concern before asking for Face ID:

```swift
let d = try kernel.deliberate(Proposal(tool: "files.delete", action: .fileDelete(path: path)))
// Record what the APP saw (never text the model wrote):
let listing = try d.record(.toolOutput, fileInfoText)
// The model drafts a concern citing those ids (prompt below); the kernel checks every quote.
let text = try d.challenge(json: modelConcernJSON)
speak(text)

if let outcome = try d.respond(proceed: ownerSaidYes, reason: ownersWords), !outcome.proceeds {
    return  // cancelled; nothing runs
}
let outcome = try d.accept()                 // Jarvis stops arguing
if outcome.proceeds {
    let token = try OwnerApproval(seeds: seeds).approve(
        [ApprovalItem(tool: "files.delete", action: .fileDelete(path: path), ceiling: .t2)],
        reason: "Delete \(fileName)")[0]
    try d.carryOut(token: token)              // still checked by Sentinel
}
```

A prompt for the concern (send it with the ledger entries and their ids):

```
You may object to the instruction below, or not. If you object, reply with
JSON only: {"summary": "...", "evidence": [...]}. Evidence items are
{"kind":"verified_fact","quote":"<exact words copied from one source>","source_id":"src-N"},
{"kind":"inference","statement":"...","based_on":["src-N", ...]} or
{"kind":"uncertainty","statement":"..."}. Quote only words that appear in
the sources exactly. If you have no evidence, say so with an uncertainty.
```

A concern whose quotes do not match is refused with `quote_not_in_source`; ask
the model again or proceed without one. Jarvis gets at most three challenges.

## 7. Making it sound like Jarvis

ULTRON supplies the substance; the voice is Jarvis's. UltronKit also includes
a SwiftUI `AssistantOrb` for the voice indicator. It matches the dark grid and
luminous blue orb direction from the design reference; use its state to keep
the visual synchronized with the actual audio lifecycle:

```swift
import SwiftUI
import UltronKit

struct AlfredVoiceIndicator: View {
    let isListening: Bool
    let isThinking: Bool
    let isSpeaking: Bool

    private var orbState: AssistantOrbState {
        if isSpeaking { return .speaking }
        if isThinking { return .thinking }
        if isListening { return .listening }
        return .idle
    }

    var body: some View {
        AssistantOrb(state: orbState, diameter: 168)
    }
}
```

The orb honours the system Reduce Motion accessibility setting and exposes
a state-specific accessibility label. The Jarvis app source is not part of
this repository, so the app's existing voice screen still needs to place this
view and drive it from its real listening, model and speech-synthesis states.

Good voice and interaction fits:

* Speak challenge text as advice, then the owner's options: "Before I do that:
  this deletes the only copy of your 2025 tax return. Shall I proceed?"
* Read `MateResult.spoken` as-is; it is short and exact.
* On a denial, say the reason plainly ("That approval has already been used;
  I need a fresh one.") using the codes in the README's troubleshooting table.

---

# Part 2: How the Jarvis iPhone app uses UltronKit

The Jarvis iPhone app shows up on the phone as "Alfred". This part describes
what UltronKit offers and how the app is built around it. It describes
behaviour only; no app code is copied here. Nothing in this part has been
tested on an iPhone: it comes from reading the source and from the package's
own unit tests. Claims that the code does not back up are marked
`[unverified]`.

## 8. Screen frames

Alfred sees other apps through a ReplayKit broadcast, not through the camera or
screenshots.

* The "Alfred Screen" broadcast extension writes the newest frame to the App
  Group `group.com.myjarvis.app`, in a file called `screen.jpg`.
* It writes at most one frame per second, as a JPEG scaled so its longest side
  is at most 1280 pixels.
* The app treats a frame older than 6 seconds as "sharing has stopped". The
  pilot does the same (section 9).
* On a static screen the extension re-writes the last frame once a second, so
  a quiet screen does not look like a stopped broadcast. `[unverified]` The
  extension code writes only when ReplayKit hands it a new video sample, and it
  has no timer; whether ReplayKit keeps delivering samples on a still screen
  has not been checked on a device.
* `ScreenFrames` (UltronKit) knows the App Group and builds the file path. It
  has no default for the file name: pass `screen.jpg` as
  `latestFrameRelativePath`. Reading the frame through the kernel is a
  `files.read` inside the App Group, which still needs a token.

## 9. The screen pilot

`Pilot.swift` is the iPhone port of the Freefall screen agent. On iOS no app
can tap, type or scroll inside another app, so the pilot guides and opens: it
looks at the shared screen, decides one step at a time, and either points the
owner at something to tap, speaks, opens a link, runs a Shortcut, waits or
finishes.

### Public types

| Type | What it is |
|---|---|
| `PilotFrame` | One frame: JPEG bytes, pixel width and height, capture time. The bytes are never logged. |
| `PilotRisk` | `low`, `medium`, `high`, ordered. |
| `PilotRule` | A reason a step counts as high risk, with a short `explanation` for the prompt. |
| `PilotAction` | A validated action: `point`, `openURL`, `runShortcut`, `say`, `wait`, `done`. |
| `PilotStep` | A valid reply: thought, action, text, declared risk, effective risk, matched rules. |
| `PilotRefusal` | Why a reply was refused. A fixed phrase; it never quotes the reply. |
| `PilotReply` | The strict parser: `parse(_:width:height:)`. |
| `PilotRules`, `PilotPrompt` | The local text rules, and the system prompt for a screen size. |
| `PilotLogEntry`, `PilotHistoryEntry`, `PilotDecision` | The redacted log and the history sent back to the model. |
| `PilotDependencies`, `PilotRun`, `PilotOutcome` | The injected outside world, one guided run, and how it ended. |

### The reply

The model must answer with exactly one JSON object with exactly these keys:
`thought`, `action`, `x`, `y`, `text`, `risk_level`. One optional code fence is
tolerated. A repeated key, a missing or extra key, or a reply over 16 KB is
refused.

Allowed actions:

| Action | `x`, `y` | `text` |
|---|---|---|
| `point` | integers inside the frame | what to tap, 1 to 200 characters. Jarvis says it with a region such as "near the top right". |
| `open_url` | null | the link. Schemes: `https`, `mailto`, `tel`, `sms`, `facetime`, `facetime-audio`. An `https` link needs a host. |
| `run_shortcut` | null | the Shortcut name, 1 to 100 characters |
| `say` | null | what to say, 1 to 500 characters |
| `wait` | null | up to 500 characters; pauses 2 seconds |
| `done` | null | a short summary, up to 500 characters |

### Refused actions

`click`, `double_click`, `type`, `hotkey` and `scroll` are Freefall actions.
They are refused with "iOS lets no app tap or type into another app", because
iOS offers no way for one app to act inside another. The log records the action
name so the owner can see what the model tried.

### The text rules

Every text field is checked before anything else runs:

* More than 2000 characters, control characters, and invisible or direction-
  changing characters (zero-width spaces, direction overrides, private-use
  characters) are refused.
* Text that involves a card number, a one-time or verification code, a CAPTCHA,
  or entering a password or passcode is refused, and the owner is told to do
  that step themselves.
* Text about paying or buying, deleting or resetting, or signing out, the Apple
  Account or a bank raises the step to high risk.

### Risk only goes up

The effective risk is never lower than what the model declared. A risk level
that is not `low`, `medium` or `high` counts as high. Local rules can only add
reasons: the model said high, a Shortcut, a contact link (`mailto`, `tel`,
`sms`, `facetime`, `facetime-audio`), or the payment, delete or account words
above. An `https` link follows the model's risk unless its text matches a word
rule. The code marks that choice as an owner decision still pending.

### Confirm, stop, step cap and frame age

* **Confirm.** A high-risk step is shown to the owner with the reasons, through
  the injected `confirm` closure. No answer, or no UI, counts as a decline.
  `wait` and `done` are never confirmed because they do nothing.
* **Stop.** The run checks the stop flag before and after the model call, before
  and after confirming, and before carrying out the step. A stop pressed while
  the model was deciding wins, even over `done`.
* **Step cap.** At most 20 steps (`PilotRun.stepLimit`). A smaller `maxSteps`
  is allowed; a larger one is clamped to 20. The run then ends with `stepCap`.
* **Frame age.** A run needs a fresh frame before each step; a frame older than
  6 seconds, empty, or dated more than 2 seconds in the future stops the run
  with "screen sharing stopped". `[unverified]` The code checks the frame again
  just before `perform`, so the screen cannot move on while the owner
  confirms. `Pilot.swift` is being revised, so this second check may change.

A failed model call is retried once after one second.

### The log entry

`PilotLogEntry` is one line per step: step number, action name, risk, `x` and
`y` for `point`, the length of the text, the decision (`acted`, `refused`,
`declined`, `stopped`, `failed`), a fixed reason phrase and the names of the
matched rules. It never holds the image, the text, the thought, or any key. The
app appends these to `pilot-log.jsonl` in its Application Support folder
(owner-only file mode).

### What the app adds

The app side is a controller that wires the run to the phone: it reads
`screen.jpg` and takes its modification time as the capture time, asks the
vision model, shows an Allow sheet for high-risk steps, speaks `point` and `say`
text, and shows a big Stop button. Opening a link or running a Shortcut needs
Alfred in front, because iOS opens links and shows Face ID only then. If Alfred
is in the background, the app posts a "tap to continue" notification and waits
up to 2 minutes; after that the step counts as declined. Of the model's text,
only the spoken instruction is shown.

## 10. The model spend meter

`ModelMeter` puts a hard cap on cloud model calls (and voice calls). It is built
on `UltronThrottle` and keeps a ledger on disk, so a restart does not forget
what was spent.

### The price table

`PriceTable` maps a model id to input and output prices, in micro-dollars per
million tokens, as the owner typed them from the provider's pricing page.
There are no default prices. A model the owner has not priced cannot be called:
`begin` throws `noPrice`. Zero is allowed when entered (local models). A price
above $1,000 per million tokens is refused as a typo, and so is a model id
outside 1 to 200 characters.

`MeterSettings` holds the cap, the window (at least 60 seconds), concurrent
calls (1 to 8), and the per-call input and output token limits.

### begin, finish, abandon

1. `begin(model:inputTokens:maxOutputTokens:)` reserves the worst case: every
   input and output token at the owner's price, rounded up. It returns a
   `MeterTicket`.
2. `finish(_:usage:)` charges what the call used, after a reply or after a
   failure once the request was sent. With no usage (the provider reported
   none, or the call failed) the worst case is charged. It returns true if the
   circuit breaker is now open. A ticket works once, on the meter that issued
   it.
3. `abandon(_:)` releases a call that never left the device, without charging.

An overspend opens a circuit breaker. While it is open, every call is refused
until the owner resets it.

### TokenUsage per provider

| Provider | Input | Output |
|---|---|---|
| OpenAI-compatible | `prompt_tokens` | `completion_tokens` |
| Gemini | `promptTokenCount`, which already includes cached tokens, plus `toolUsePromptTokenCount` | `candidatesTokenCount` plus `thoughtsTokenCount` |
| Anthropic | `input_tokens` + `cache_creation_input_tokens` + `cache_read_input_tokens` | `output_tokens`, which already includes thinking |

A missing or null optional count is 0. A count that is not a whole non-negative
number, or a missing required count, gives `nil`, and the call is then charged
at the worst case. Cache tokens are charged at the plain input price, which is
slightly wrong (reads cost less, writes more); the app sends no cache control,
so those counts are normally 0.

### The ledger

The ledger is a JSON Lines file with one `{"t", "kind", "micros", "model"}`
object per line, plus a `ticket` string (a hex meter id and a counter) on hold,
release and newer spend lines. It holds no prompts, replies or keys. Kinds are
`hold`, `spend`, `release`, `reset` and `trip`. It is created owner-only, each line is synced as it is written, and
entries are never deleted. At launch the meter adds up the spend after the last
reset marker that is still inside the window. If that reaches the cap, calls
are refused until the owner resets. `begin` writes a `hold` line at the call's
worst-case cost, and `finish` or `abandon` settles it with a `spend` or
`release` line. A call killed in between leaves its hold unsettled, and the
next launch counts the hold at its worst case.

### Reset and recovery, with owner approval

* `resetCircuit(owner:reason:)` asks for Face ID, closes the breaker, writes a
  reset marker, and starts a new spending period.
* `recoverDamagedLedger(at:owner:reason:)` is for a ledger the meter refuses to
  open. After Face ID it renames the file to `<name>.damaged-<unix seconds>`
  (kept, never deleted), starts a fresh ledger with one reset marker, and
  returns the kept file's URL. If the owner check fails, nothing changes.

### Errors (`MeterError`)

`noPrice`, `inputTooLarge`, `outputTooLarge`, `circuitOpen`,
`refused(reason:)` (the throttle said no, for example `spend_exhausted`),
`overflow`, `unknownTicket`, `invalidSettings`, `invalidPrice`,
`corruptLedger(line:)`, `ledger`, and `ledgerUnwritable`. The last means a
finished call's spend line could not be written: the call is still charged, and
`begin` refuses new calls until the line is written.

## 11. Chess: "find checkmate"

`ChessVision` has two parts.

* `ChessVision.fenPrompt` is the text sent to a vision model with the
  screenshot. It asks for one line of FEN, to assume the side at the bottom
  moves if it is not shown, and for `UNREADABLE` if the board is not clear.
* `ChessVision.solve(modelReply:maxMoves:nodeBudget:)` takes the first line of
  the reply and runs the forced-mate search. `UNREADABLE` or an empty line
  throws "the board could not be read". The app limits `maxMoves` to 1 to 6.

`MateResult` fields:

| Field | Meaning |
|---|---|
| `outcome` | `mate`, `no_mate`, `already_checkmate`, `stalemate`, or an undecided result when the budget ran out |
| `method` | how a mate was found; anything other than `full_width` means a shorter quiet mate was not ruled out |
| `lineUci`, `lineSan` | the winning line in UCI and in standard notation |
| `notes` | things the solver changed or could not know |
| `fen` | the position as the solver used it |
| `spoken` | one sentence to say aloud |

A screenshot cannot show castling or en passant rights. The solver drops any
right that is impossible for the position and reports that in `notes`. A right
that is possible but wrong cannot be caught, so the app always adds that the
answer is proven for the position as read, and can be wrong if those rights
differ. The search is exact for the position it is given; the weak point is the
vision model's reading of the board.

## 12. Owner approval in the app

* The owner key is an Ed25519 seed in the Keychain: this device only, not
  synced or backed up, readable only after Face ID (or the passcode fallback).
  The app creates it on first launch and keeps only the public key beside it,
  which is not secret, so the kernel starts without a Face ID prompt.
* Each action gets its own single-use token, approved with Face ID. A token
  covers exactly one action. The kernel's own default cap on token lifetime is
  3600 seconds; the app sets it to 300, and mints tokens for 120 seconds, to
  leave room for a passcode fallback.
* The app builds its kernel with process execution off (also the kernel
  default) and `builtinFileTools: false` (also the kernel default; the section 2
  example turns them on). Its workspace roots are its storage folder and the
  shared app-group container.
* An `https` link maps onto the NETWORK resource (host and port; port 443 when
  none is given). The app registers one tool that opens the link only if it
  matches the approved host and port, and reports whether iOS opened it.
* Other schemes (a Shortcuts link, `mailto`, `tel` and so on) cannot be approved
  through the kernel. `[unverified, under review]` The process resource names
  an absolute executable path, and the kernel refuses process execution on
  iPhone, so a Shortcut has no honest mapping today. The app opens contact
  links directly and relies on the pilot's confirmation for them.
* In the pilot, only a high-risk `https` or Shortcut step the owner has just
  allowed goes through Face ID. Approval needs Alfred in front.

## 13. Freefall parity

| Freefall (Mac) | iPhone |
|---|---|
| screenshot (ImageGrab) | ReplayKit broadcast frames (`screen.jpg`) |
| click(x, y) | a spoken "point" instruction |
| type | not possible; never types passwords, cards or codes |
| hotkey, scroll | not possible on iOS (a spoken instruction instead) |
| (new) | `open_url`, `run_shortcut` |
| risk gating and confirmations | the text rules, the Allow sheet, and Face ID for high-risk opens |
| emergency stop hotkey | the big Stop button (iOS has no global hotkeys) |
| step cap | 20 |
| spend meter, price table, `--reset-spend` | `ModelMeter`, the Spending settings, and "reset spend" plus Face ID |
| redacted log | `pilot-log.jsonl`, lengths only |
| CAPTCHAs | refused |
| HiDPI scaling | not applicable |
| global hotkeys | Siri, Shortcuts and the Action button `[unverified]` |

The Spending settings and the "reset spend" phrase are not in the app files read
for this guide, so that row follows the plan, not the code. `[unverified]`
