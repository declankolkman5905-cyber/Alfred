import Foundation

/// The lifecycle of an action prepared for the owner.
/// Preparing and previewing never creates a capability token or runs a tool.
public enum PreparedActionState: String, Sendable, Equatable {
    case prepared
    case requestingConsent
    case executing
    case completed
    case failed
    case cancelled
}

/// A read-only preview of one exact proposed action, followed by a separate
/// owner-consent step before the tool can run.
///
/// Use `read(using:)` for read-only file access. Use
/// `confirmExecution(using:)` for any action that can change state or reach
/// an external service. The latter must only be called from the app's explicit
/// confirmation control, after the UI has displayed `summary` and
/// `classification`. The owner key is accessed only after that call begins.
public final class PreparedAction: @unchecked Sendable {
    private let kernel: UltronKernel
    private let lock = NSLock()
    private var currentState: PreparedActionState = .prepared

    /// The immutable proposal that will be authorized if the owner agrees.
    public let proposal: Proposal
    /// Policy preview. This is informational and is not itself permission.
    public let classification: Classification
    /// Plain-language description for the native consent sheet.
    public let summary: String

    init(kernel: UltronKernel, proposal: Proposal, classification: Classification) {
        self.kernel = kernel
        self.proposal = proposal
        self.classification = classification
        self.summary = Self.describe(proposal)
    }

    /// Current lifecycle state.
    public var state: PreparedActionState {
        lock.lock()
        defer { lock.unlock() }
        return currentState
    }

    /// Cancels an action that has not yet begun requesting owner consent.
    /// Returns false once consent or execution has started.
    @discardableResult
    public func cancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard currentState == .prepared else { return false }
        currentState = .cancelled
        return true
    }

    /// Reads one file after a distinct owner consent event. Only file-read
    /// actions classified as T0 are allowed through this path.
    @discardableResult
    public func read(
        using owner: OwnerApproval,
        reason: String = "Allow Jarvis to read this information",
        input: Data = Data()
    ) throws -> Data {
        guard case .fileRead = proposal.action else {
            throw UltronError.denied(reason: "read_consent_only_allows_reads")
        }
        guard classification.classified, classification.tier == .t0 else {
            throw UltronError.denied(reason: "read_action_not_classified_as_t0")
        }
        try validate(owner: owner, reason: reason)
        return try perform(owner: owner, reason: reason, ceiling: .t0, input: input)
    }

    /// Requests explicit owner approval for a non-read action, then issues a
    /// single-use token whose ceiling is the kernel's own classification.
    /// A caller cannot choose or raise the tier.
    @discardableResult
    public func confirmExecution(
        using owner: OwnerApproval,
        reason: String,
        input: Data = Data()
    ) throws -> Data {
        if case .fileRead = proposal.action {
            throw UltronError.denied(reason: "use_read_consent_for_read_actions")
        }
        guard classification.classified, let ceiling = classification.tier else {
            throw UltronError.denied(reason: "action_not_classified")
        }
        try validate(owner: owner, reason: reason)
        return try perform(owner: owner, reason: reason, ceiling: ceiling, input: input)
    }

    private func validate(owner: OwnerApproval, reason: String) throws {
        guard owner.subject == proposal.subject else {
            throw UltronError.invalidArgument("owner_subject_mismatch")
        }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reason.utf8.count <= 512 else {
            throw UltronError.invalidArgument("consent_reason_must_be_1_to_512_bytes")
        }
    }

    private func perform(
        owner: OwnerApproval,
        reason: String,
        ceiling: Tier,
        input: Data
    ) throws -> Data {
        lock.lock()
        guard currentState == .prepared else {
            lock.unlock()
            throw UltronError.denied(reason: "consent_not_pending")
        }
        currentState = .requestingConsent
        lock.unlock()

        let token: String
        do {
            // KeychainSeedProvider invokes the native Face ID / passcode
            // sheet here. No token exists before the owner consents.
            let tokens = try owner.approve(
                [ApprovalItem(tool: proposal.tool, action: proposal.action, ceiling: ceiling)],
                reason: reason,
                lifetime: 300
            )
            guard let issued = tokens.first else {
                throw UltronError.internalError("owner approval returned no capability")
            }
            token = issued
        } catch {
            lock.lock()
            if currentState == .requestingConsent { currentState = .prepared }
            lock.unlock()
            throw error
        }

        lock.lock()
        currentState = .executing
        lock.unlock()

        do {
            let request = ExecuteRequest(
                subject: proposal.subject,
                tool: proposal.tool,
                action: proposal.action,
                token: token
            )
            let output = try kernel.execute(request, input: input)
            lock.lock()
            currentState = .completed
            lock.unlock()
            return output
        } catch {
            // Sentinel consumes a single-use token before invoking the tool.
            // A tool failure may have partially completed an external action,
            // so this prepared item is terminal and cannot be retried.
            lock.lock()
            currentState = .failed
            lock.unlock()
            throw error
        }
    }

    private static func describe(_ proposal: Proposal) -> String {
        switch proposal.action {
        case .fileRead(let path):
            return "Read file: \(path)"
        case .fileWrite(let path, let mode):
            return "Write file (\(mode.rawValue)): \(path)"
        case .fileDelete(let path):
            return "Delete file: \(path)"
        case .networkConnect(let host, let port):
            return "Connect to \(host):\(port)"
        case .processExecute(let executable, let args):
            return "Run \(executable) with arguments: \(args.joined(separator: " "))"
        }
    }
}

public extension UltronKernel {
    /// Prepares an action for display and owner review. This is a pure preview:
    /// no owner prompt is shown, no token is issued, and no tool is run.
    func prepare(_ proposal: Proposal) throws -> PreparedAction {
        let preview = try classify(proposal.action)
        return PreparedAction(kernel: self, proposal: proposal, classification: preview)
    }
}
