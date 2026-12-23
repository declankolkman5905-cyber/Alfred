import SwiftUI

/// Settings → Owner key: the state of ULTRON's owner key, and the only way to replace it.
struct OwnerKeyView: View {
    @State private var status: OwnerKeyStatus?
    @State private var confirming = false
    @State private var working = false
    @State private var note = ""

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: statusLabel)
            } footer: {
                Text(statusDetail)
            }
            Section {
                Button(working ? "Resetting…" : "Reset owner key", role: .destructive) { confirming = true }
                    .disabled(working || status == nil || status == .unavailable)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A reset deletes the owner key and makes a new one, after you confirm with Face ID or your passcode. Do it after Face ID changes; the old key stops working.")
                    if !note.isEmpty { Text(note) }
                }
            }
        }
        .eveningPage()
        .navigationTitle("Owner key")
        .task { await refresh() }
        .confirmationDialog("Reset the owner key?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Reset owner key", role: .destructive) { reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Alfred deletes the owner key and makes a new one. Recorded spending stays as it is.")
        }
    }

    private var statusLabel: String {
        switch status {
        case .ready: return "Ready"
        case .needsReset: return "Needs reset"
        case .notSetUp: return "Not set up"
        case .unavailable: return "Unavailable"
        case nil: return "Checking…"
        }
    }

    private var statusDetail: String {
        switch status {
        case .ready:
            return "Risky actions ask for your Face ID before Alfred does them."
        case .needsReset:
            return "The owner key can't be used, for example after Face ID changed. Reset it to approve actions again."
        case .notSetUp:
            return "Alfred creates the owner key the next time it starts. You can also reset to create one now."
        case .unavailable:
            return "The Keychain can't be reached right now, so owner approval is off."
        case nil:
            return ""
        }
    }

    private func refresh() async {
        status = await UltronHost.shared.ownerKeyStatus
    }

    private func reset() {
        working = true
        note = ""
        Task {
            do {
                try await UltronHost.shared.resetOwnerKey()
                note = "The owner key was reset."
            } catch {
                note = error.localizedDescription
            }
            await refresh()
            working = false
        }
    }
}
