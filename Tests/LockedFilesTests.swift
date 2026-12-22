import XCTest
@testable import Jarvis
import UltronKit

/// The first question after a start may come on a locked iPhone; what it needs must be readable there.
final class LockedFilesTests: XCTestCase {
    func testPricesAndLimitsCanBeReadOnALockedIPhone() throws {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ultron")
        try Spending.shared.setPrice("test:locked", ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1))
        defer { _ = try? Spending.shared.setPrice("test:locked", nil) }
        let kind = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("prices.json").path)[.protectionKey] as? FileProtectionType
        XCTAssertNotEqual(kind, .complete)
        XCTAssertNotEqual(kind, .completeUnlessOpen)
    }
}
