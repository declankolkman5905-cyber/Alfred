import ARKit
import SceneKit
import XCTest
@testable import Jarvis

final class TableButlerTests: XCTestCase {
    func testUnsupportedWorldTrackingShowsGracefulFallback() {
        XCTAssertEqual(
            TableButlerRules.initialStatus(cameraPermission: .authorized, worldTrackingSupported: false),
            .unsupported
        )
        XCTAssertTrue(TableButlerStatus.unsupported.message.contains("without the tabletop view"))
    }

    func testAuthorizedCameraStartsSurfaceSearch() {
        XCTAssertEqual(
            TableButlerRules.initialStatus(cameraPermission: .authorized, worldTrackingSupported: true),
            .lookingForTable
        )
    }

    func testUndeterminedCameraRequestsPermissionBeforeTracking() {
        XCTAssertEqual(
            TableButlerRules.initialStatus(cameraPermission: .notDetermined, worldTrackingSupported: true),
            .requestingCamera
        )
    }

    func testDeniedCameraOffersSettingsAndExplainsFallback() {
        let status = TableButlerRules.initialStatus(cameraPermission: .denied, worldTrackingSupported: true)
        XCTAssertEqual(status, .cameraDenied)
        XCTAssertTrue(status.needsSettings)
        XCTAssertFalse(status.canRetry)
        XCTAssertTrue(status.message.contains("remains available"))
    }

    func testRestrictedCameraDoesNotStartTracking() {
        let status = TableButlerRules.initialStatus(cameraPermission: .restricted, worldTrackingSupported: true)
        XCTAssertEqual(status, .cameraRestricted)
        XCTAssertTrue(status.needsSettings)
        XCTAssertFalse(status.canRetry)
    }

    func testProceduralFigureHasNamedPartsAndNoExternalAssetRequirement() {
        let figure = TableButlerFigure.make()
        XCTAssertEqual(figure.name, "alfred-table-butler")
        XCTAssertNotNil(figure.childNode(withName: "head", recursively: true))
        XCTAssertNotNil(figure.childNode(withName: "torso", recursively: true))
        XCTAssertNotNil(figure.childNode(withName: "plinth", recursively: true))
        XCTAssertNotNil(figure.childNode(withName: "hat-crown", recursively: true))
    }

    func testOnlyReasonablySizedHorizontalSurfacesAreConsidered() {
        XCTAssertTrue(TableButlerRules.acceptsHorizontalSurface(width: 0.20, depth: 0.20))
        XCTAssertTrue(TableButlerRules.acceptsHorizontalSurface(width: 0.75, depth: 0.40))
        XCTAssertFalse(TableButlerRules.acceptsHorizontalSurface(width: 0.19, depth: 0.60))
        XCTAssertFalse(TableButlerRules.acceptsHorizontalSurface(width: 0.60, depth: 0.19))
    }
}
