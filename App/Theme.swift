import SwiftUI

/// The app's colours, "midnight and brass": a night-blue sky, a butler's black tailcoat, white linen,
/// silver hair and brass fittings. Every colour in the app comes from here.
///
/// Text contrast (WCAG 2.x), on `backgroundTop` / `backgroundBottom`:
/// text 16.3 / 12.5, highlight 16.9 / 12.9, accent 9.1 / 7.0, warning 9.2 / 7.1, mutedText 9.2 / 7.1,
/// buttercream 12.4 / 9.5, pink 12.9 / 9.9, mint 11.3 / 8.7, thinking 8.6 / 6.6, speaking 9.4 / 7.2.
/// All pass AA (4.5:1).
enum Theme {
    // MARK: background
    /// Midnight at the top of the screen.
    static let backgroundTop = Color(hex: 0x0B1222)
    /// Night blue at the bottom of the screen.
    static let backgroundBottom = Color(hex: 0x1C2A44)
    static let background = LinearGradient(colors: [backgroundTop, backgroundBottom],
                                           startPoint: .top, endPoint: .bottom)

    // MARK: roles
    /// Tint, labels and controls: polished brass.
    static let accent = Color(hex: 0xD4B06A)
    /// "Heard you" and other bright highlights: white linen.
    static let highlight = Color(hex: 0xF6F3EC)
    /// Busy thinking: the cool glow behind his head.
    static let thinking = Color(hex: 0x8FB3D9)
    /// Talking: warm brass.
    static let speaking = Color(hex: 0xD9B26F)
    /// Problems the user should notice.
    static let warning = Color(hex: 0xF2A65A)
    /// Body text.
    static let text = Color(hex: 0xF4EFE6)
    /// Quieter labels, such as "YOU" in the transcript.
    static let mutedText = Color(hex: 0xAEB7C6)

    // MARK: legacy names
    // These names come from the old palette and other files still use them. They are kept, with butler
    // values in the same roles, until a rename after the merge.
    /// The waveform's second colour, above `accent`: pale champagne brass.
    static let pink = Color(hex: 0xE9D5A6)
    /// Medium risk: a pale amber, between `mint` and `warning`.
    static let buttercream = Color(hex: 0xEAD08A)
    /// Low risk: sage green.
    static let mint = Color(hex: 0xA9D3B5)

    // MARK: the butler
    /// Skin in the light, and where it turns away.
    static let skin = Color(hex: 0xEBC9AE)
    static let skinShade = Color(hex: 0xD2A88B)
    /// Creases, the nose's shadow and the lid line.
    static let skinLine = Color(hex: 0xA97C63)
    /// Silver hair, its shadow and its sheen.
    static let hair = Color(hex: 0xC3C8CF)
    static let hairShade = Color(hex: 0x8E949C)
    static let hairHighlight = Color(hex: 0xE6E9ED)
    /// Eyebrows: the hair's grey, a shade darker so they read at small sizes.
    static let brow = Color(hex: 0x7D838C)
    static let moustache = Color(hex: 0xB4B9C0)
    /// Grey-blue eyes.
    static let iris = Color(hex: 0x4A5E78)
    /// The tailcoat, and the satin sheen on its lapels.
    static let coat = Color(hex: 0x15171C)
    static let lapelSheen = Color(hex: 0x2A2E36)
    static let waistcoat = Color(hex: 0x7A808A)
    static let waistcoatShade = Color(hex: 0x5E646E)
    /// The shirt, collar, pocket square and the whites of the eyes.
    static let shirt = Color(hex: 0xF6F3EC)
    static let shirtShade = Color(hex: 0xDAD5CB)
    static let bowTie = Color(hex: 0x0D0E11)
    /// Brass in shadow: the rim of the lapel pin and the buttons.
    static let brassShade = Color(hex: 0x9C7E3E)
    /// Inside the open mouth.
    static let mouthInside = Color(hex: 0x5A2E2E)
    /// Soft outline around the figure.
    static let outline = Color(hex: 0x1B1F27)
    /// Catch-lights and glints.
    static let shine = Color(hex: 0xFFFFFF)
}

private extension Color {
    /// An sRGB colour from 0xRRGGBB.
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

extension View {
    /// Lists and forms on the same evening blue as the main screen.
    func eveningPage() -> some View {
        scrollContentBackground(.hidden).background(Theme.background.ignoresSafeArea())
    }
}
