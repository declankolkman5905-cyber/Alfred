import SwiftUI
import UIKit

/// Alfred's pictures, cut from the owner's own artwork (App/Butler). A missing file shows a plain symbol, never a crash.
enum ButlerArt {
    static let names = ["city", "standby", "listening", "yes", "thinking", "tray",
                        "talk-closed", "talk-small", "talk-medium", "talk-wide", "blink"]

    static func picture(_ name: String) -> UIImage? { UIImage(named: "butler-\(name)") }

    static func image(_ name: String) -> Image {
        picture(name).map { Image(uiImage: $0) } ?? Image(systemName: "person.fill")
    }
}
