import CryptoKit
import Network
import XCTest

/// Alfred's tapping helper. iOS lets only a test runner touch other apps, so this is a "test" that a Mac starts
/// (tools/hand.sh) and that then waits for Alfred. It listens on this iPhone's own loopback address, answers only
/// messages signed with the key of this start, and can do one thing: tap once in an app that the owner allows.
/// It cannot type, swipe, unlock, or tell anyone what is on the screen.
final class Hand: XCTestCase {
    private var once = HandSignal.Once()
    private var busy = false
    private var ready: HandSignal.Ready?
    private let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    @MainActor func testServe() throws {
        continueAfterFailure = true
        guard let key = HandSignal.key(ProcessInfo.processInfo.environment[HandSignal.environmentKey]) else {
            XCTFail("No key. Start me with tools/hand.sh.")
            return
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: HandSignal.port)!)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        var failed: NWError?
        listener.stateUpdateHandler = { if case let .failed(error) = $0 { failed = error } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            // Whoever connects and says nothing is dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 * HandSignal.lifetime) { connection.cancel() }
            HandCall.read(connection) { message in
                MainActor.assumeIsolated {
                    guard let self, let message, let reply = self.reply(to: message, key: key) else { connection.cancel(); return }
                    connection.send(content: HandCall.frame(reply), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: .main)
        print("ALFRED HAND READY")
        while failed == nil { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.5)) }
        XCTFail("The helper stopped listening.")
    }

    /// nil, and so no answer at all, for a message that is not from Alfred, too old, or seen before.
    @MainActor private func reply(to message: Data, key: SymmetricKey) -> Data? {
        guard let ask = HandSignal.open(HandSignal.Ask.self, from: message, part: "ask", key: key), once.admits(ask) else { return nil }
        var answer = HandSignal.Answer(id: ask.id)
        if ask.kind != .hello {
            // Looking and tapping spin the run loop, so a second ask can arrive in the middle of it.
            if busy { answer.refusal = .busy } else {
                busy = true
                defer { busy = false }
                if ask.kind == .look { answer.refusal = look(ask) } else {
                    answer.refusal = tap(ask)
                    answer.tapped = answer.refusal == nil
                }
            }
        }
        return try? HandSignal.seal(answer, part: "answer|" + ask.id, key: key)
    }

    /// Everything slow and every rule. nil: Alfred may now ask for the tap.
    @MainActor private func look(_ ask: HandSignal.Ask) -> HandRules.Refusal? {
        ready = nil
        guard (0...1).contains(ask.x), (0...1).contains(ask.y) else { return .failed }
        let front = HandApp.all.filter { ask.apps.contains($0.id) && XCUIApplication(bundleIdentifier: $0.id).state == .runningForeground }
        guard front.count == 1, let app = front.first else { return .notYourApp }
        if screen.alerts.firstMatch.exists { return .covered }
        let size = screen.frame.size
        guard size.width > 0, size.height > size.width,
              let tree = try? XCUIApplication(bundleIdentifier: app.id).snapshot() else { return .failed }
        guard tree.frame.height > tree.frame.width else { return .turned }
        let spot = CGPoint(x: ask.x * size.width, y: ask.y * size.height)
        if let refusal = HandRules.refusal(says: ask.says, things: things(at: spot, in: tree), drawn: app.drawn) { return refusal }
        ready = .init(id: ask.id, app: app.id, x: ask.x, y: ask.y, time: Date().timeIntervalSince1970)
        return nil
    }

    @MainActor private func tap(_ ask: HandSignal.Ask) -> HandRules.Refusal? {
        guard let found = ready, found.allows(ask), XCUIApplication(bundleIdentifier: found.app).state == .runningForeground else { ready = nil; return .failed }
        ready = nil
        let size = screen.frame.size
        let spot = CGPoint(x: ask.x * size.width, y: ask.y * size.height)
        screen.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: spot.x, dy: spot.y)).tap()
        return nil
    }

    /// Everything under the point, outermost first. A child can stick out of its parent, so every branch is followed.
    private func things(at spot: CGPoint, in tree: XCUIElementSnapshot) -> [HandRules.Thing] {
        var out: [HandRules.Thing] = []
        func visit(_ element: XCUIElementSnapshot) {
            let kind = Self.kind(element.elementType)
            // The app's and the window's own names say nothing about the spot. An open alert counts wherever it is.
            if ![.application, .window].contains(element.elementType), element.frame.contains(spot) || kind == .alert {
                out.append(.init(kind: kind, label: element.label, identifier: element.identifier))
            }
            element.children.forEach(visit)
        }
        visit(tree)
        return out
    }

    private static func kind(_ type: XCUIElement.ElementType) -> HandRules.Thing.Kind {
        switch type {
        case .button, .menuItem, .link, .switch, .toggle, .cell, .tab, .menuButton, .popUpButton, .toolbarButton: return .button
        case .staticText, .image, .icon: return .text
        case .textField, .textView, .searchField: return .field
        case .secureTextField: return .secure
        case .key, .keyboard: return .key
        case .alert, .sheet, .dialog: return .alert
        default: return .other
        }
    }
}
