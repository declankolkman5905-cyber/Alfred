import Foundation
import UltronKit

/// The pure rules behind the spend meter: when the owner may save prices or limits, and what
/// each refusal says. No files, Keychain or UI here, so these are tested on their own.
enum SpendRules {
    // MARK: saving prices and limits

    static let circuitOpenSentence = "Spending is stopped. Reset spend first."
    static let unwrittenSentence = "Spend records haven't been saved yet. Try again in a moment."

    enum SaveDecision: Equatable {
        /// Write the new value; the meter is rebuilt from the files before the next call.
        case save
        /// Nothing changed: write nothing and keep the meter.
        case unchanged
        /// Write nothing and keep the meter; the sentence says why.
        case refuse(String)
    }

    /// Whether a new price list or new limits may replace `current`. A save rebuilds the meter,
    /// so it is refused while the breaker is open (only an owner reset closes it) and while the
    /// meter holds spend records it hasn't written (a rebuild would lose them).
    static func save<T: Equatable>(_ new: T, over current: T, circuitOpen: Bool, unwrittenLines: Bool) -> SaveDecision {
        if unwrittenLines { return .refuse(unwrittenSentence) }
        if circuitOpen { return .refuse(circuitOpenSentence) }
        return new == current ? .unchanged : .save
    }

    // MARK: saving price rows

    /// A row the owner never edited, or never had filled, keeps its saved price; saving never deletes a price the owner didn't clear.
    static func pricesToSave(saved: [String: ModelPrice], fields: [String: ModelPrice], edited: Set<String>) -> [String: ModelPrice] {
        var result = saved
        for key in edited {
            if let newPrice = fields[key] {
                result[key] = newPrice
            } else {
                result.removeValue(forKey: key)
            }
        }
        return result
    }

    // MARK: free services only

    static let chargesSentence = "That service charges for every use, and I'm set to use only free ones. The switch is in Settings, under Spending."
    static let notFreeSentence = "I'm set to use only free services, and this one has a price in Settings, under Spending. If it is free for you, enter 0 there."

    /// Whether the service behind a price key can answer without charging: Gemini, Groq and ElevenLabs have a free tier,
    /// OpenRouter marks its free models, and a server of the owner's own costs nothing. Anything unknown charges.
    static func canBeFree(_ key: String) -> Bool {
        if key.hasPrefix("openrouter:") { return key.hasSuffix(":free") }
        return ["gemini:", "groq:", "custom:", "voice:gemini:", "voice:elevenlabs:"].contains { key.hasPrefix($0) }
    }

    /// Why "Only free services" stops a call; nil when it may go on. A missing price is left to the meter, which refuses it.
    static func paidRefusal(_ key: String, _ price: ModelPrice?) -> Refusal? {
        guard canBeFree(key) else { return Refusal(message: chargesSentence) }
        guard let price, price.inputMicrosPerMillion > 0 || price.outputMicrosPerMillion > 0 else { return nil }
        return Refusal(message: notFreeSentence, tryNextModel: true)
    }

    // MARK: refused calls

    struct Refusal: Equatable {
        var message: String
        /// Another model in the list may still be tried.
        var tryNextModel = false
        var overLimit = false
    }

    static let noPriceSentence = "I need this model's prices first: Settings, Spending."
    static let ledgerUnwritableSentence = "I can't save my spending records, so cloud calls stay stopped until they're saved."

    /// What the assistant says when the meter refuses a call.
    static func refusal(_ e: MeterError) -> Refusal {
        switch e {
        case .noPrice:
            return Refusal(message: noPriceSentence, tryNextModel: true)
        case .inputTooLarge, .outputTooLarge, .overflow:
            return Refusal(message: "That request is over the limit for one cloud call, so I didn't send it.")
        case .circuitOpen:
            return Refusal(message: "I've reached the spending limit. Cloud calls are paused until you reset spending in Settings, Spending.")
        case .refused(let reason) where reason == "agent_slots_exhausted" || reason == "context_tokens_exhausted":
            return Refusal(message: "Too many cloud calls are running at once. Ask me again in a moment.")
        case .refused:
            return Refusal(message: "I've reached the spending limit for now. Calls resume as older spending leaves the window.", overLimit: true)
        case .ledgerUnwritable:
            return Refusal(message: ledgerUnwritableSentence)
        case .corruptLedger, .ledger, .unknownTicket:
            return Refusal(message: "My spending record has a problem, so I won't make cloud calls until it's repaired.")
        case .invalidSettings, .invalidPrice:
            return Refusal(message: "My spending settings aren't valid. Check them in Settings, Spending.")
        }
    }

    // MARK: owner reset

    static let resetNotAuthenticatedSentence = "Spending was not reset: Face ID didn't confirm the owner, or the owner key isn't set up yet."
    static let resetNotSavedSentence = "Spending was not reset: the reset couldn't be saved to the spending record. Try again."
    static let resetFailedSentence = "Spending was not reset: something went wrong. Try again."

    /// Why `ModelMeter.resetCircuit` failed. Only a failed or cancelled owner check mentions Face ID;
    /// the meter reports ledger lines it couldn't write as `MeterError`.
    static func resetFailure(_ e: Error) -> String {
        if let u = e as? UltronError, u == .denied(reason: "owner_not_authenticated") { return resetNotAuthenticatedSentence }
        if e is MeterError { return resetNotSavedSentence }
        return resetFailedSentence
    }
}
