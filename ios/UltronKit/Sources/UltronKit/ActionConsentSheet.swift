import SwiftUI

/// Native owner-facing consent UI for one immutable prepared action.
///
/// The sheet does not execute tools itself. Its callbacks should invoke
/// `PreparedAction.read(using:)` or `PreparedAction.confirmExecution(using:)`
/// off the main thread with the app's Keychain-backed `OwnerApproval`.
public struct ActionConsentSheet: View {
    public let preparedAction: PreparedAction
    public let onRead: () -> Void
    public let onExecute: () -> Void
    public let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss

    public init(
        preparedAction: PreparedAction,
        onRead: @escaping () -> Void,
        onExecute: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.preparedAction = preparedAction
        self.onRead = onRead
        self.onExecute = onExecute
        self.onCancel = onCancel
    }

    private var isReadAction: Bool {
        if case .fileRead = preparedAction.proposal.action { return true }
        return false
    }

    private var canRead: Bool {
        isReadAction
            && preparedAction.classification.classified
            && preparedAction.classification.tier == .t0
            && preparedAction.state == .prepared
    }

    private var canExecute: Bool {
        !isReadAction
            && preparedAction.classification.classified
            && preparedAction.classification.tier != nil
            && preparedAction.state == .prepared
    }

    private var tierLabel: String {
        preparedAction.classification.tier?.rawValue ?? "UNCLASSIFIED"
    }

    public var body: some View {
        VStack(spacing: 20) {
            AssistantOrb(state: .idle, diameter: 72)
                .frame(height: 112)
                .padding(.top, 8)

            VStack(spacing: 8) {
                Text(isReadAction ? "Read information?" : "Review this action")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                Text(preparedAction.summary)
                    .font(.body.monospaced())
                    .foregroundStyle(.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("CONSEQUENCE TIER")
                        .font(.caption.weight(.semibold))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.60))
                    Spacer()
                    Text(tierLabel)
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(preparedAction.classification.classified ? .cyan : .orange)
                }
                if let reasons = preparedAction.classification.reasons, !reasons.isEmpty {
                    ForEach(Array(reasons.enumerated()), id: \.offset) { entry in
                        Label(entry.element.replacingOccurrences(of: "_", with: " "),
                              systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                } else if !preparedAction.classification.classified {
                    Label("The kernel could not classify this action. It cannot be approved here.",
                          systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))

            if isReadAction {
                Button(action: onRead) {
                    Label("Allow read", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .disabled(!canRead)
                .accessibilityHint("Grants one T0 read after owner authentication.")
            } else {
                Button(action: onExecute) {
                    Label("Execute action", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!canExecute)
                .accessibilityHint("Requests owner authentication and executes this exact action once.")
            }

            Button(role: .cancel) {
                _ = preparedAction.cancel()
                onCancel()
                dismiss()
            } label: {
                Text("Cancel")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.white.opacity(0.82))
            .disabled(preparedAction.state != .prepared)
        }
        .padding(24)
        .frame(maxWidth: 440)
        .background(Color(red: 0.006, green: 0.014, blue: 0.045).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
    }
}
