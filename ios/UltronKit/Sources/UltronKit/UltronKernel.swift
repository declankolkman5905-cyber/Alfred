import Foundation
import UltronFFI

/// Errors reported by the kernel.
public enum UltronError: Error, Equatable, Sendable {
    /// The kernel refused; the tool did not run. `reason` is a stable code
    /// such as `token_already_used` or `consequence_exceeds_ceiling`.
    case denied(reason: String)
    /// Authorized, but the tool failed.
    case toolFailed(String)
    case invalidArgument(String)
    case alreadyExists
    /// A hard limit refused: `reason` is a code such as `spend_exhausted`
    /// or `circuit_open`.
    case limitExceeded(reason: String)
    case configuration(String)
    case internalError(String)
}

private let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return e
}()

/// Calls a C function that returns a buffer through (out, out_len).
func callOut(_ body: (UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>) -> Int32) -> (Int32, Data) {
    var out: UnsafeMutablePointer<UInt8>?
    var len = 0
    let code = body(&out, &len)
    guard let out else { return (code, Data()) }
    let data = Data(bytes: out, count: len)
    ultron_bytes_free(out, len)
    return (code, data)
}

func withBytes<T>(_ data: Data, _ body: (UnsafePointer<UInt8>?, Int) -> T) -> T {
    data.withUnsafeBytes { raw in body(raw.bindMemory(to: UInt8.self).baseAddress, raw.count) }
}

func check(_ code: Int32, _ data: Data) throws -> Data {
    let text = String(decoding: data, as: UTF8.self)
    switch code {
    case ULTRON_OK: return data
    case ULTRON_DENIED: throw UltronError.denied(reason: text)
    case ULTRON_TOOL_FAILED: throw UltronError.toolFailed(text)
    case ULTRON_INVALID_ARGUMENT: throw UltronError.invalidArgument(text)
    case ULTRON_ALREADY_EXISTS: throw UltronError.alreadyExists
    case ULTRON_LIMIT_EXCEEDED: throw UltronError.limitExceeded(reason: text)
    default: throw UltronError.internalError("code \(code): \(text)")
    }
}

/// A Swift tool body: runs only after the kernel authorized the call.
public typealias ToolBody = @Sendable (ToolInvocation, Data) throws -> Data

private final class ToolBox {
    let body: ToolBody
    init(_ body: @escaping ToolBody) { self.body = body }
}

/// C entry point for every Swift tool. Captures nothing; finds the Swift
/// closure through `context`. Any thrown error is reported as a failure.
private let trampoline: UltronToolFn = { context, invPtr, invLen, inPtr, inLen, output in
    guard let context, let output, let invPtr else { return 1 }
    let box = Unmanaged<ToolBox>.fromOpaque(context).takeUnretainedValue()
    let input = (inLen > 0 && inPtr != nil) ? Data(bytes: inPtr!, count: inLen) : Data()
    do {
        let invocation = try JSONDecoder().decode(ToolInvocation.self, from: Data(bytes: invPtr, count: invLen))
        let result = try box.body(invocation, input)
        let rc = withBytes(result) { ptr, n in ultron_output_write(output, ptr, n) }
        return rc == ULTRON_OK ? 0 : 1
    } catch {
        let message = Data(String(describing: error).utf8)
        _ = withBytes(message) { ptr, n in ultron_output_write(output, ptr, n) }
        return 1
    }
}

/// The ULTRON kernel: Keystone (tokens), Aegis (decisions) and Sentinel
/// (enforcement), running in Rust inside the app.
public final class UltronKernel: @unchecked Sendable {
    let handle: OpaquePointer
    private var tools: [ToolBox] = []
    private let lock = NSLock()

    public init(configuration: KernelConfiguration) throws {
        let config = try jsonEncoder.encode(configuration)
        var err: UnsafeMutablePointer<UInt8>?
        var errLen = 0
        let h = withBytes(config) { ptr, n in ultron_kernel_new(ptr, n, &err, &errLen) }
        var message = ""
        if let err {
            message = String(decoding: Data(bytes: err, count: errLen), as: UTF8.self)
            ultron_bytes_free(err, errLen)
        }
        guard let h else { throw UltronError.configuration(message) }
        handle = h
    }

    deinit { ultron_kernel_free(handle) }

    /// Registers a tool. The body runs only for authorized calls naming it.
    public func registerTool(_ name: String, _ body: @escaping ToolBody) throws {
        let box = ToolBox(body)
        lock.lock(); defer { lock.unlock() }
        let code = name.withCString { ultron_register_tool(handle, $0, trampoline, Unmanaged.passUnretained(box).toOpaque()) }
        _ = try check(code, Data())
        tools.append(box) // keeps the closure alive as long as the kernel
    }

    /// Authorizes the request and runs the tool. Throws `.denied` without
    /// running anything if the token does not cover exactly this action.
    @discardableResult
    public func execute(_ request: ExecuteRequest, input: Data = Data()) throws -> Data {
        let req = try jsonEncoder.encode(request)
        let (code, data) = callOut { out, outLen in
            withBytes(req) { rp, rn in withBytes(input) { ip, inLen in ultron_execute(handle, rp, rn, ip, inLen, out, outLen) } }
        }
        return try check(code, data)
    }

    /// Classification preview. Authorizes nothing.
    public func classify(_ action: Action) throws -> Classification {
        let a = try jsonEncoder.encode(action)
        let (code, data) = callOut { out, outLen in withBytes(a) { ultron_classify(handle, $0, $1, out, outLen) } }
        return try JSONDecoder().decode(Classification.self, from: try check(code, data))
    }

    /// Revokes a token before it expires.
    public func revoke(token: String) throws {
        let t = Data(token.utf8)
        let code = withBytes(t) { ultron_revoke_token(handle, $0, $1) }
        if code == ULTRON_DENIED {
            throw UltronError.denied(reason: "token_invalid_or_untrusted")
        }
        _ = try check(code, Data())
    }
}

/// Free functions of the kernel library.
public enum Ultron {
    public static var version: String { String(cString: ultron_version()) }

    /// A fresh owner seed. Store it with `OwnerKeyStore`, never in plain files.
    public static func generateSeed() throws -> [UInt8] {
        var seed = [UInt8](repeating: 0, count: 32)
        _ = try check(ultron_generate_seed(&seed), Data())
        return seed
    }

    public static func publicKey(seed: [UInt8]) throws -> [UInt8] {
        guard seed.count == 32 else { throw UltronError.invalidArgument("seed must be 32 bytes") }
        var pk = [UInt8](repeating: 0, count: 32)
        _ = try check(ultron_public_key(seed, &pk), Data())
        return pk
    }

    /// Signs a single-use capability token for exactly one action.
    public static func issueToken(seed: [UInt8], request: IssueRequest) throws -> String {
        guard seed.count == 32 else { throw UltronError.invalidArgument("seed must be 32 bytes") }
        let req = try jsonEncoder.encode(request)
        let (code, data) = callOut { out, outLen in withBytes(req) { ultron_issue_token(seed, $0, $1, out, outLen) } }
        return String(decoding: try check(code, data), as: UTF8.self)
    }

    /// Canonical identity bytes of a resource JSON (parity checks).
    public static func canonicalResource(json: Data) throws -> Data {
        let (code, data) = callOut { out, outLen in withBytes(json) { ultron_canonical_resource($0, $1, out, outLen) } }
        return try check(code, data)
    }

    /// Forced-mate search for a position read from the screen (FEN).
    /// Runs synchronously: call it off the main thread. The search stops at
    /// whichever comes first: `nodeBudget` positions (the default 2M takes
    /// about 15 s at worst on an M1-class chip) or `timeLimit` seconds of
    /// wall clock (whole milliseconds, clamped to 1...120000). When either
    /// runs out it reports `unknown` rather than guessing; memory is capped
    /// at roughly 150 MB whatever the budget. The kernel's JSON entry rejects
    /// out-of-range values, so `maxMoves` is clamped to 1...10 and
    /// `nodeBudget` to at least 1 before they are sent.
    public static func solveMate(fen: String, maxMoves: UInt8 = 5, nodeBudget: UInt64 = 2_000_000,
                                 timeLimit: TimeInterval = 20) throws -> MateResult {
        let millis = timeLimit.isNaN ? 20_000 : Int(min(max((timeLimit * 1000).rounded(), 1), 120_000))
        let request: [String: Any] = [
            "fen": fen, "max_moves": Int(min(max(maxMoves, 1), 10)), "node_budget": max(nodeBudget, 1),
            "time_limit_ms": millis,
        ]
        let json = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys, .withoutEscapingSlashes])
        let (code, data) = callOut { out, outLen in withBytes(json) { ultron_chess_solve_json($0, $1, out, outLen) } }
        return try JSONDecoder().decode(MateResult.self, from: try check(code, data))
    }
}

extension Array where Element == UInt8 {
    /// Lowercase hex, as `KernelConfiguration.trustedOwnerKeys` expects.
    public var hex: String { map { String(format: "%02x", $0) }.joined() }
}
