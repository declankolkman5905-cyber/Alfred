import CryptoKit
import Foundation
import Network

/// One question to the helper and its answer, over this iPhone's own loopback address. Nothing leaves the device.
enum HandCall {
    enum Failure: Error { case notRunning, timedOut, badAnswer }

    static func send(_ ask: HandSignal.Ask, key: SymmetricKey, port: UInt16 = HandSignal.port, timeout: TimeInterval = 12) async throws -> HandSignal.Answer {
        let message = try HandSignal.seal(ask, part: "ask", key: key)
        let reply = try await exchange(frame(message), port: port, timeout: timeout)
        guard let answer = HandSignal.open(HandSignal.Answer.self, from: reply, part: "answer|" + ask.id, key: key), answer.id == ask.id
        else { throw Failure.badAnswer }
        return answer
    }

    /// Four bytes of length, then the message.
    static func frame(_ message: Data) -> Data {
        withUnsafeBytes(of: UInt32(message.count).bigEndian) { Data($0) } + message
    }

    /// Reads one framed message; nil when it is too long, cut off or empty.
    static func read(_ connection: NWConnection, then: @escaping (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { head, _, _, _ in
            guard let head, head.count == 4 else { then(nil); return }
            let length = head.reduce(0) { $0 << 8 | Int($1) }
            guard (1...HandSignal.longest).contains(length) else { then(nil); return }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, _ in
                then(body?.count == length ? body : nil)
            }
        }
    }

    private static func exchange(_ data: Data, port: UInt16, timeout: TimeInterval) async throws -> Data {
        let queue = DispatchQueue(label: "alfred.hand.call")
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            var open: CheckedContinuation<Data, Error>? = continuation   // only touched on `queue`
            func finish(_ result: Result<Data, Error>) { open?.resume(with: result); open = nil }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: data, completion: .contentProcessed { error in
                        if error != nil { finish(.failure(Failure.notRunning)) }
                    })
                    read(connection) { finish($0.map { .success($0) } ?? .failure(Failure.badAnswer)) }
                case .waiting, .failed, .cancelled: finish(.failure(Failure.notRunning))   // nobody listens
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(Failure.timedOut)) }
        }
    }
}
