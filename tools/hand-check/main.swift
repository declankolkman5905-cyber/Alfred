import Foundation

// Asks the helper from the Mac, for a simulated iPhone (it shares the Mac's loopback address).
// usage: ALFRED_HAND_KEY=… hand-check hello | tap X Y "what he says" APP…
let arguments = CommandLine.arguments
guard let key = HandSignal.key(ProcessInfo.processInfo.environment[HandSignal.environmentKey]), arguments.count > 1 else { print("no key or no question"); exit(2) }
var ask = HandSignal.Ask(kind: arguments[1] == "tap" ? .tap : .hello)
if ask.kind == .tap, arguments.count > 5, let x = Double(arguments[2]), let y = Double(arguments[3]) {
    (ask.x, ask.y, ask.says, ask.apps) = (x, y, arguments[4], Array(arguments[5...]))
}
let started = Date()
do {
    var answer: HandSignal.Answer
    if ask.kind == .tap {
        var look = ask
        look.kind = .look; look.id = UUID().uuidString
        answer = try await HandCall.send(look, key: key)
        ask.look = look.id; ask.time = Date().timeIntervalSince1970
        if answer.refusal == nil { answer = try await HandCall.send(ask, key: key) }
    } else { answer = try await HandCall.send(ask, key: key) }
    print(answer.tapped ? "tapped" : answer.refusal.map { "refused: \($0.rawValue)" } ?? "hello", String(format: "%.2f s", Date().timeIntervalSince(started)))
} catch { print("no answer: \(error)"); exit(1) }
