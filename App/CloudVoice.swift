import Foundation
import UltronKit

// Cloud text-to-speech: request building, response parsing and PCM → WAV.
// Pure Foundation on purpose (no UIKit, no networking of its own): the caller
// passes the function that sends a request, so this file can be tested on a Mac.
// Every request is metered by characters through Spending (the owner's spend meter).
//
// Sources (checked December 2026):
//   OpenAI      https://developers.openai.com/api/reference/resources/audio/subresources/speech/methods/create
//   Gemini      https://aistudio.google.com/docs/speech-generation
//   ElevenLabs  https://elevenlabs.io/docs/api-reference/text-to-speech/convert
//               https://elevenlabs.io/docs/api-reference/voices/search
//   Bland AI    https://docs.bland.ai/api-v2/post/audio-speech

struct CloudVoiceOption: Hashable, Identifiable {
    let id: String
    let name: String
}

enum CloudProvider: String, CaseIterable, Identifiable {
    case openai, gemini, elevenlabs, bland
    var id: String { rawValue }

    var label: String {
        switch self {
        case .openai: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .elevenlabs: return "ElevenLabs"
        case .bland: return "Bland AI"
        }
    }

    /// Keychain account. OpenAI and Gemini reuse the keys saved for the AI brain.
    var keyAccount: String { "key." + rawValue }

    /// True when the key is entered in the Voice settings (not shared with the AI brain).
    var hasOwnKey: Bool { self == .elevenlabs || self == .bland }

    var keyHelp: String {
        switch self {
        case .openai: return "Uses your OpenAI key from AI brain."
        case .gemini: return "Uses your Gemini key from AI brain."
        case .elevenlabs: return "elevenlabs.io → Developers → API keys"
        case .bland: return "app.bland.ai → API keys"
        }
    }

    var defaultVoice: String {
        switch self {
        case .openai: return "marin"
        case .gemini: return "Kore"
        case .elevenlabs: return ""
        case .bland: return "coral"
        }
    }

    /// Built-in voices. ElevenLabs voices belong to each account, so they are loaded with the key.
    var voices: [CloudVoiceOption] {
        switch self {
        case .openai:
            return ["marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer", "verse"]
                .map { CloudVoiceOption(id: $0, name: $0.capitalized) }
        case .gemini:
            return ["Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus", "Aoede", "Callirrhoe", "Autonoe",
                    "Enceladus", "Iapetus", "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi",
                    "Laomedeia", "Achernar", "Alnilam", "Schedar", "Gacrux", "Pulcherrima", "Achird",
                    "Zubenelgenubi", "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat"]
                .map { CloudVoiceOption(id: $0, name: $0) }
        case .elevenlabs:
            return []
        case .bland:
            let speakers: [(String, [String])] = [("River", ["alloy", "ash", "coral", "fable"]),
                                                  ("Karen", ["amber", "august", "lily", "nova", "shimmer"]),
                                                  ("Matthew", ["ballad", "blue", "echo", "onyx", "sage", "verse"])]
            return speakers.flatMap { who, names in names.map { CloudVoiceOption(id: $0, name: "\(who) (\($0))") } }
        }
    }
}

enum CloudVoiceError: Error, Equatable {
    case noKey
    case noVoice
    case http(status: Int, code: String?)
    case badAudio
    case network
    /// A request ran past its time limit (URLError.timedOut).
    case timeout
    /// The spend meter refused the request; nothing was sent.
    case spending(String)

    /// Safe for the on-screen log: never contains a key or the text being spoken.
    var logDetail: String {
        switch self {
        case .noKey: return "no API key saved"
        case .noVoice: return "no voice chosen; load your voice list in Settings, Voice"
        case let .http(status, code): return "HTTP \(status)" + (code.map { ", \($0)" } ?? "")
        case .badAudio: return "unplayable audio"
        case .network: return "network error"
        case .timeout: return "timed out"
        case let .spending(why): return why
        }
    }
}

enum CloudVoice {
    static let maxCharacters = 1500
    static let openAIModel = "gpt-4o-mini-tts"
    static let geminiModel = "gemini-3.8-flash-tts"
    static let elevenLabsModel = "eleven_flash_v2_5"
    static let blandModel = "btts-3"
    /// Gemini's documented audio: 24 kHz, mono, 16-bit signed little-endian PCM.
    static let geminiSampleRate = 24000
    static let timeout: TimeInterval = 30

    /// Short style line for the providers whose API takes one (OpenAI `instructions`, Gemini `speech_metadata`).
    static let butlerStyle = "Speak as a polished, understated British butler: calm, courteous, measured."
    /// Most pages of voices read from ElevenLabs.
    static let maxVoicePages = 10

    typealias Send = (URLRequest) async throws -> (Int, Data)

    /// The model each engine's requests use; with the provider it names the voice's price.
    static func model(_ p: CloudProvider) -> String {
        switch p {
        case .openai: return openAIModel
        case .gemini: return geminiModel
        case .elevenlabs: return elevenLabsModel
        case .bland: return blandModel
        }
    }

    /// Builds the request, sends it with `send`, and returns audio AVAudioPlayer can play.
    /// The spend meter is charged for the characters sent; a refusal throws `.spending`.
    static func synthesize(_ p: CloudProvider, text: String, voice: String, key: String, send: Send) async throws -> Data {
        let req = try request(p, text: text, voice: voice, key: key)
        let characters = UInt64(String(text.prefix(maxCharacters)).count)
        let ticket: SpendTicket
        do {
            ticket = try Spending.shared.beginVoice(model: Spending.voiceKey(p, model(p)), characters: characters)
        } catch {
            let why = error.localizedDescription
            throw CloudVoiceError.spending(why == Spending.noPriceSentence ? "no price for this voice in Settings, Spending"
                                           : [SpendRules.chargesSentence, SpendRules.notFreeSentence].contains(why)
                                           ? "only free services are allowed in Settings, Spending" : "refused by the spend meter")
        }
        if Task.isCancelled { Spending.shared.abandon(ticket); throw CancellationError() }
        let status: Int, data: Data
        do {
            (status, data) = try await send(req)
        } catch is CancellationError {
            Spending.shared.finish(ticket, usage: nil)
            throw CancellationError()
        } catch {
            Spending.shared.finish(ticket, usage: nil)
            throw (error as? URLError)?.code == .timedOut ? CloudVoiceError.timeout : CloudVoiceError.network
        }
        // A 4xx was refused before any voice ran: it costs nothing. Anything else is charged for its characters;
        // a 5xx with no usage is settled at the full reservation, as on the chat path.
        Spending.shared.finish(ticket, usage: SpendEstimate.costsNothing(status: status) ? TokenUsage(input: 0, output: 0)
                                                : status >= 500 ? nil : TokenUsage(input: characters, output: 0))
        return try audio(p, status: status, data: data)
    }

    // MARK: requests
    static func request(_ p: CloudProvider, text: String, voice: String, key: String) throws -> URLRequest {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { throw CloudVoiceError.noKey }
        let v = voice.isEmpty ? p.defaultVoice : voice
        guard !v.isEmpty else { throw CloudVoiceError.noVoice }
        let input = String(text.prefix(maxCharacters))
        switch p {
        case .openai:
            return post("https://api.openai.com/v1/audio/speech", ["Authorization": "Bearer " + k],
                        ["model": openAIModel, "input": input, "voice": v, "response_format": "mp3", "instructions": butlerStyle])
        case .gemini:
            let body: [String: Any] = [
                "model": geminiModel,
                "store": false,   // otherwise Google keeps the spoken text for days
                "input": [["type": "user_input", "content": [
                    ["type": "text", "text": input, "annotations": [["type": "speech_metadata", "style": butlerStyle]]]
                ]]],
                "response_format": ["type": "audio"],
                "generation_config": ["speech_config": [["voice": v]]]
            ]
            return post("https://generativelanguage.googleapis.com/v1beta/interactions", ["x-goog-api-key": k], body)
        case .elevenlabs:
            let id = v.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? v
            return post("https://api.elevenlabs.io/v1/text-to-speech/\(id)?output_format=mp3_44100_128", ["xi-api-key": k],
                        ["text": input, "model_id": elevenLabsModel])
        case .bland:
            return post("https://api.bland.ai/v2/audio/speech", ["Authorization": "Bearer " + k],
                        ["model": blandModel, "voice": v, "input": input, "response_format": "mp3"])
        }
    }

    /// Lists the voices in the owner's ElevenLabs account.
    static func elevenLabsVoicesRequest(key: String, pageToken: String? = nil) throws -> URLRequest {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { throw CloudVoiceError.noKey }
        var url = "https://api.elevenlabs.io/v2/voices?page_size=100"
        if let t = pageToken, !t.isEmpty {
            url += "&next_page_token=" + (t.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? t)
        }
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: timeout)
        req.httpMethod = "GET"
        req.setValue(k, forHTTPHeaderField: "xi-api-key")
        return req
    }

    private static func post(_ url: String, _ headers: [String: String], _ body: [String: Any]) -> URLRequest {
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (h, v) in headers { req.setValue(v, forHTTPHeaderField: h) }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return req
    }

    // MARK: responses
    static func audio(_ p: CloudProvider, status: Int, data: Data) throws -> Data {
        guard (200..<300).contains(status) else { throw CloudVoiceError.http(status: status, code: errorCode(data)) }
        guard !data.isEmpty else { throw CloudVoiceError.badAudio }
        guard p == .gemini else { return data }
        return try geminiAudio(data)
    }

    /// Gemini returns JSON; the audio is base64 in steps[type=model_output].content[type=audio].data.
    /// The documented default is a complete WAV file; bare PCM gets a WAV header added.
    static func geminiAudio(_ data: Data) throws -> Data {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let steps = root["steps"] as? [[String: Any]] else { throw CloudVoiceError.badAudio }
        let items = steps.filter { $0["type"] as? String == "model_output" }
            .flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
            .filter { $0["type"] as? String == "audio" }
        guard let item = items.last, let b64 = item["data"] as? String,
              let bytes = Data(base64Encoded: b64), !bytes.isEmpty else { throw CloudVoiceError.badAudio }
        let mime = (item["mime_type"] as? String ?? "").lowercased()
        if isWAV(bytes) || mime.contains("mp3") || mime.contains("mpeg") || mime.contains("ogg") { return bytes }
        let rate = (item["sample_rate"] as? Int) ?? geminiSampleRate
        let channels = (item["channels"] as? Int) ?? 1
        return wav(pcm: bytes, sampleRate: rate, channels: channels, bitsPerSample: 16)
    }

    static func elevenLabsVoices(status: Int, data: Data) throws -> [CloudVoiceOption] {
        guard (200..<300).contains(status) else { throw CloudVoiceError.http(status: status, code: errorCode(data)) }
        return try elevenLabsPage(data).voices.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// One page of GET /v2/voices: `voices`, `has_more`, and `next_page_token` (null on the last page).
    static func elevenLabsPage(_ data: Data) throws -> (voices: [CloudVoiceOption], next: String?) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = root["voices"] as? [[String: Any]] else { throw CloudVoiceError.badAudio }
        let voices = list.compactMap { v -> CloudVoiceOption? in
            guard let id = v["voice_id"] as? String, !id.isEmpty else { return nil }
            return CloudVoiceOption(id: id, name: (v["name"] as? String) ?? id)
        }
        let token = root["next_page_token"] as? String
        return (voices, (root["has_more"] as? Bool) == true && token?.isEmpty == false ? token : nil)
    }

    /// Every voice in the account: follows `next_page_token` while `has_more`, up to `maxVoicePages` pages.
    static func elevenLabsAllVoices(key: String, send: Send) async throws -> [CloudVoiceOption] {
        var all: [CloudVoiceOption] = []
        var seen = Set<String>()
        var token: String?
        for _ in 0..<maxVoicePages {
            let req = try elevenLabsVoicesRequest(key: key, pageToken: token)
            let status: Int, data: Data
            do { (status, data) = try await send(req) } catch is CancellationError { throw CancellationError() } catch {
                throw (error as? URLError)?.code == .timedOut ? CloudVoiceError.timeout : CloudVoiceError.network
            }
            guard (200..<300).contains(status) else { throw CloudVoiceError.http(status: status, code: errorCode(data)) }
            let page = try elevenLabsPage(data)
            all += page.voices.filter { seen.insert($0.id).inserted }
            guard let next = page.next else { break }
            token = next
        }
        return all.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// A short machine-readable error code from an error body, safe to show in the log.
    /// Messages are never used: some providers echo part of the key in them.
    static func errorCode(_ data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var candidates: [Any?] = []
        if let e = root["error"] as? [String: Any] { candidates += [e["code"], e["status"], e["type"]] }
        if let d = root["detail"] as? [String: Any] { candidates += [d["status"], d["code"]] }
        if let d = root["detail"] as? [[String: Any]], let first = d.first { candidates.append(first["type"]) }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-")
        for c in candidates {
            guard let s = c as? String, !s.isEmpty, s.count <= 40,
                  s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { continue }
            return s
        }
        return nil
    }

    // MARK: PCM → WAV
    static func isWAV(_ d: Data) -> Bool {
        d.count >= 12 && d.prefix(4) == Data("RIFF".utf8) && d.subdata(in: 8..<12) == Data("WAVE".utf8)
    }

    /// Wraps little-endian PCM in a 44-byte RIFF/WAVE header.
    static func wav(pcm: Data, sampleRate: Int, channels: Int, bitsPerSample: Int) -> Data {
        let blockAlign = channels * bitsPerSample / 8
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(truncatingIfNeeded: v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { var x = UInt16(truncatingIfNeeded: v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count + pcm.count % 2)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1)                              // PCM
        u16(channels)
        u32(sampleRate)
        u32(sampleRate * blockAlign)        // byte rate
        u16(blockAlign)
        u16(bitsPerSample)
        d.append(contentsOf: Array("data".utf8)); u32(pcm.count)
        d.append(pcm)
        if pcm.count % 2 == 1 { d.append(0) }   // RIFF: an odd-sized chunk is followed by one pad byte
        return d
    }
}
