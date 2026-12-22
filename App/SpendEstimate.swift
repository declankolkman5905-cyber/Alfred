import Foundation

/// Upper bounds for what one cloud call can cost, before it is sent. Pure: no SwiftUI, UIKit or
/// UltronKit, so spend-tests can copy and test it. The meter reserves these numbers and trips its
/// breaker if a call costs more, so every number here must be at least the real one.
enum SpendEstimate {
    /// How a provider counts image tokens.
    enum ImageRule { case anthropic, openai, gemini, largest }

    static let tokensPerMessage: UInt64 = 10
    /// The app's original Anthropic max_tokens.
    static let anthropicOutputCap: UInt64 = 1_500
    /// For a hard question: Claude's thinking counts toward its reply limit.
    static let anthropicHardOutputCap: UInt64 = 4_000
    /// The largest side `UIImage.jpegBase64` sends.
    static let maxImageSide = 1_280

    /// The output cap for a call: the owner's Longest reply, lowered to `cap` when there is one.
    static func outputTokens(longestReply: UInt64, cap: UInt64?) -> UInt64 {
        min(longestReply, cap ?? .max)
    }

    /// A 4xx with no usage was refused before any model ran: it costs nothing. Anything else with no
    /// usage (5xx gateway errors can still bill) is settled at the full reservation.
    static func costsNothing(status: Int) -> Bool { (400..<500).contains(status) }

    /// Upper bound on the tokens for text: a token is at least one UTF-8 byte.
    static func textTokens(_ s: String) -> UInt64 { UInt64(s.utf8.count) }

    static func imageTokens(_ rule: ImageRule, width: Int, height: Int) -> UInt64 {
        let w = max(1, width), h = max(1, height)
        switch rule {
        case .anthropic:
            return UInt64((w * h + 749) / 750)
        case .gemini:
            return max(2_240, 258 * UInt64(ceilDiv(w, 768) * ceilDiv(h, 768)))
        case .openai:
            // High detail: fit in 2048 x 2048, then scale the shorter side to 768 (enlarging if need be).
            var fw = Double(w), fh = Double(h)
            let fit = min(1, 2_048 / max(fw, fh))
            fw *= fit; fh *= fit
            let up = 768 / min(fw, fh)
            fw *= up; fh *= up
            // The tiny nudge keeps float error from rounding a tile count down.
            let tiles = UInt64((fw / 512 * (1 + 1e-9)).rounded(.up) * (fh / 512 * (1 + 1e-9)).rounded(.up))
            return 2_833 + 5_667 * tiles
        case .largest:
            return max(imageTokens(.anthropic, width: w, height: h),
                       imageTokens(.openai, width: w, height: h),
                       imageTokens(.gemini, width: w, height: h))
        }
    }

    /// The most an image no wider than `maxImageSide` can cost when its size is unknown.
    static func worstImageTokens(_ rule: ImageRule) -> UInt64 {
        (1...maxImageSide).map { imageTokens(rule, width: maxImageSide, height: $0) }.max() ?? 0
    }

    /// Input tokens for a request body: its JSON bytes (system prompt, messages, tool definitions and
    /// tool results are all in it), plus 10 per message, plus each image by the provider's formula.
    /// Image data is left out of the bytes; its size is read from the JPEG itself.
    static func inputTokens(_ body: [String: Any], rule: ImageRule) throws -> UInt64 {
        var images: [[String: Any]] = []
        func strip(_ value: Any) -> Any {
            if let d = value as? [String: Any] {
                let type = d["type"] as? String
                let geminiImage = (d["inlineData"] as? [String: Any])?["data"] != nil
                if geminiImage || type == "image_url" || (type == "image" && d["source"] != nil) {
                    images.append(d)
                    return [String: Any]()
                }
                return d.mapValues(strip)
            }
            if let a = value as? [Any] { return a.map(strip) }
            return value
        }
        let json = try JSONSerialization.data(withJSONObject: strip(body))
        var total = UInt64(json.count)
        let messages = (body["messages"] as? [Any])?.count ?? (body["contents"] as? [Any])?.count ?? 0
        total += UInt64(messages) * tokensPerMessage
        for image in images {
            if let size = jpegSize(imageData(image)) {
                total += imageTokens(rule, width: size.width, height: size.height)
            } else {
                total += worstImageTokens(rule)
            }
        }
        return total
    }

    private static func ceilDiv(_ a: Int, _ b: Int) -> Int { (a + b - 1) / b }

    /// The base64 text of an image part, decoded; nil when it is not there.
    private static func imageData(_ part: [String: Any]) -> Data? {
        var text: String?
        if let d = (part["inlineData"] as? [String: Any])?["data"] as? String { text = d }
        else if let d = (part["source"] as? [String: Any])?["data"] as? String { text = d }
        else if let u = (part["image_url"] as? [String: Any])?["url"] as? String,
                let comma = u.firstIndex(of: ",") { text = String(u[u.index(after: comma)...]) }
        return text.flatMap { Data(base64Encoded: $0) }
    }

    /// Width and height from a JPEG's start-of-frame marker; nil if it isn't one.
    static func jpegSize(_ data: Data?) -> (width: Int, height: Int)? {
        guard let d = data.map({ [UInt8]($0) }), d.count > 4, d[0] == 0xFF, d[1] == 0xD8 else { return nil }
        var i = 2
        while i + 9 < d.count {
            guard d[i] == 0xFF else { i += 1; continue }
            let m = d[i + 1]
            if m == 0xFF { i += 1; continue }
            if m == 0xD8 || m == 0x01 || (0xD0...0xD7).contains(m) { i += 2; continue }
            if (0xC0...0xCF).contains(m) && m != 0xC4 && m != 0xC8 && m != 0xCC {
                let h = Int(d[i + 5]) << 8 | Int(d[i + 6]), w = Int(d[i + 7]) << 8 | Int(d[i + 8])
                return w > 0 && h > 0 ? (w, h) : nil
            }
            i += 2 + (Int(d[i + 2]) << 8 | Int(d[i + 3]))
        }
        return nil
    }
}
