import Foundation

// Grouping and sorting of the iPhone's installed voices for the Settings picker,
// and the overall deadline for cloud voice requests.
// Pure Foundation so it can be tested on a Mac; Voice.swift maps
// AVSpeechSynthesisVoice into VoiceInfo.

struct VoiceInfo: Hashable, Identifiable {
    enum Quality: Int, Comparable {
        case standard = 1, enhanced, premium
        static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
        var label: String {
            switch self {
            case .standard: return ""
            case .enhanced: return "enhanced"
            case .premium: return "premium"
            }
        }
        /// Section title in the voice picker.
        var title: String {
            switch self {
            case .standard: return "Default"
            case .enhanced: return "Enhanced"
            case .premium: return "Premium"
            }
        }
    }

    let id: String
    let name: String
    let language: String
    let quality: Quality
    var isNovelty = false
    var isPersonal = false
    var gender: Gender = .unspecified

    enum Gender: Hashable { case male, female, unspecified }
}

struct VoiceGroup: Identifiable, Hashable {
    let language: String
    let voices: [VoiceInfo]
    var id: String { language }
}

/// One section of the voice picker: a quality tier of the app's language, or one language.
struct VoiceSection: Identifiable, Hashable {
    enum Kind: Hashable {
        case quality(VoiceInfo.Quality)
        case language(String)
    }
    let kind: Kind
    let voices: [VoiceInfo]
    var id: Kind { kind }
}

enum VoiceCatalog {
    /// Installed voices by language: the app's language first, then other dialects of it,
    /// then the rest by language code. Within a language: premium, enhanced, default, then name.
    /// Personal voices are left out (they have their own engine); novelty voices only on request.
    static func groups(_ voices: [VoiceInfo], appLanguage: String, showNovelty: Bool) -> [VoiceGroup] {
        let app = normalize(appLanguage)
        let base = app.split(separator: "-").first.map(String.init) ?? app
        let kept = voices.filter { !$0.isPersonal && (showNovelty || !$0.isNovelty) }
        let byLanguage = Dictionary(grouping: kept) { normalize($0.language) }
        func rank(_ lang: String) -> Int {
            if lang == app { return 0 }
            if (lang.split(separator: "-").first.map(String.init) ?? lang) == base { return 1 }
            return 2
        }
        return byLanguage.keys
            .sorted { (rank($0), $0) < (rank($1), $1) }
            .map { lang in
                let first = byLanguage[lang]![0].language
                return VoiceGroup(language: first, voices: sorted(byLanguage[lang]!))
            }
    }

    /// The voice picker's sections. By default: the app language's voices, every dialect of
    /// its base language (en-US, en-GB, en-AU…), as Premium, Enhanced and Default.
    /// With `allLanguages`: every installed voice, grouped by language as `groups` does.
    static func sections(_ voices: [VoiceInfo], appLanguage: String, showNovelty: Bool, allLanguages: Bool) -> [VoiceSection] {
        if allLanguages {
            return groups(voices, appLanguage: appLanguage, showNovelty: showNovelty)
                .map { VoiceSection(kind: .language($0.language), voices: $0.voices) }
        }
        let base = baseLanguage(appLanguage)
        let kept = voices.filter {
            !$0.isPersonal && (showNovelty || !$0.isNovelty) && baseLanguage($0.language) == base
        }
        return [VoiceInfo.Quality.premium, .enhanced, .standard].compactMap { q in
            let tier = sorted(kept.filter { $0.quality == q })
            return tier.isEmpty ? nil : VoiceSection(kind: .quality(q), voices: tier)
        }
    }

    /// "en_GB" → "en", "EN" → "en".
    static func baseLanguage(_ code: String) -> String {
        normalize(code).split(separator: "-").first.map(String.init) ?? ""
    }

    /// The voice used when the user hasn't picked one: the best installed en-GB voice for a British butler.
    /// Male voices first, then any gender; within a group premium, enhanced, default, then name.
    /// Personal and novelty voices are never chosen. Nil when no en-GB voice is installed.
    static func britishButler(_ voices: [VoiceInfo]) -> VoiceInfo? {
        let british = voices.filter { !$0.isPersonal && !$0.isNovelty && normalize($0.language) == "en-gb" }
        return sorted(british.filter { $0.gender == .male }).first ?? sorted(british).first
    }

    static func personal(_ voices: [VoiceInfo]) -> [VoiceInfo] {
        voices.filter { $0.isPersonal }.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    static func sorted(_ voices: [VoiceInfo]) -> [VoiceInfo] {
        voices.sorted {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            return ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id)
        }
    }

    /// "en_GB" and "EN-gb" compare equal to "en-gb".
    static func normalize(_ code: String) -> String {
        code.replacingOccurrences(of: "_", with: "-").lowercased()
    }
}

/// Thrown by `withDeadline` when the operation is still running at the deadline.
struct DeadlineExceeded: Error, Equatable {}

/// Runs `operation` with an overall time limit. At the deadline the operation is cancelled
/// and `DeadlineExceeded` is thrown. Cancellation is cooperative: `operation` must honour it
/// (URLSession and Task.sleep do), because this returns only once the operation has stopped.
func withDeadline<T: Sendable>(seconds: Double, operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw DeadlineExceeded() }
        return first
    }
}
