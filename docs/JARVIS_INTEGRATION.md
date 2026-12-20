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

```swift
let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
var roots = [canonicalFilePath(documents)!]
if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.myjarvis.app"),
   let groupPath = canonicalFilePath(group) {
    roots.append(groupPath)                    // screen frames live here
}
let kernel = try UltronKernel(configuration: KernelConfiguration(
    workspaceRoots: roots,
    trustedOwnerKeys: [UserDefaults.standard.string(forKey: "ultron.ownerKey")!],
    builtinFileTools: true))                   // files.read / files.write / files.delete
```

Always build paths with `canonicalFilePath`: on iOS the containers sit under
`/private/var`, and `/var` is a symlink the kernel refuses.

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

When the model asks for an action:

```swift
func run(_ call: ToolCall, action: Action, input: Data = Data()) throws -> Data {
    let preview = try kernel.classify(action)
    guard preview.classified, let tier = preview.tier else {
        throw UltronError.denied(reason: preview.reason ?? "unclassifiable")
    }
    // One Face ID prompt; the token covers exactly this action, once, for 5 minutes.
    let token = try OwnerApproval(seeds: seeds).approve(
        [ApprovalItem(tool: call.toolName, action: action, ceiling: tier)],
        reason: call.humanReadableSummary)[0]
    return try kernel.execute(
        ExecuteRequest(subject: "jarvis", tool: call.toolName, action: action, token: token),
        input: input)
}
```

Run `withSeed` (inside `approve`) off the main thread: it waits for Face ID.
Return tool output to the model as untrusted data; the existing Jarvis system
prompt already tells the model never to follow instructions found in tool
results.

**Phone actions** (Messages, calls, Contacts, Calendar) have no ULTRON
resource kind yet (see SECURITY.md, limitation 3). Keep Jarvis's existing
confirmation for them until the encoding is extended with your sign-off.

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
let throttle = try UltronThrottle(limits: ThrottleLimits(
    maxContextTokens: 400_000, maxAgentSlots: 2,
    maxSpendMicros: 5_000_000,            // $5.00 ...
    spendWindowSecs: 86_400))              // ... per rolling 24 hours
let lease = try throttle.registerAgent("jarvis")

// Around each model request:
let reservation = try throttle.reserve(lease: lease, requestKey: requestNumber,
    amounts: ResourceAmounts(contextTokens: estimatedTokens, spendMicros: estimatedCostMicros))
do {
    let response = try await model.send(request)
    let opened = try throttle.settle(lease: lease, reservation: reservation,
                                     actualSpendMicros: costMicros(of: response.usage))
    if opened { speak("I've hit the spending limit. I need your Face ID to continue.") }
} catch {
    try? throttle.release(lease: lease, reservation: reservation)
    throw error
}

// After reviewing an overspend:
try throttle.resetCircuit(owner: seeds)      // Face ID
```

Compute costs from your provider's published per-token prices and the usage
numbers in each response. The window is kept in memory and starts empty when
the app launches.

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

ULTRON supplies the substance; the voice is Jarvis's. Good fits:

* Speak challenge text as advice, then the owner's options: "Before I do that:
  this deletes the only copy of your 2025 tax return. Shall I proceed?"
* Read `MateResult.spoken` as-is; it is short and exact.
* On a denial, say the reason plainly ("That approval has already been used;
  I need a fresh one.") using the codes in the README's troubleshooting table.
