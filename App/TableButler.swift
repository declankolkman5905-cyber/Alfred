import ARKit
import AVFoundation
import SceneKit
import SwiftUI
import UIKit

/// Camera permission is kept separate from ARKit so the fallback rules can be tested without a camera.
enum TableButlerCameraPermission: Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .notDetermined: self = .notDetermined
        @unknown default: self = .restricted
        }
    }
}

enum TableButlerStatus: Equatable {
    case idle
    case requestingCamera
    case lookingForTable
    case placed
    case unsupported
    case cameraDenied
    case cameraRestricted
    case interrupted
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "Alfred is ready"
        case .requestingCamera: return "May I see the table?"
        case .lookingForTable: return "Finding a place to stand"
        case .placed: return "At your service"
        case .unsupported: return "AR is unavailable"
        case .cameraDenied: return "Camera access is off"
        case .cameraRestricted: return "Camera access is restricted"
        case .interrupted: return "AR is paused"
        case .failed: return "Alfred couldn't start AR"
        }
    }

    var message: String {
        switch self {
        case .idle:
            return "Open the camera view when you'd like Alfred to join you."
        case .requestingCamera:
            return "Alfred needs camera access to find a flat surface. The camera is used only while this view is open."
        case .lookingForTable:
            return "Move your iPhone slowly over a well-lit, flat surface. Alfred will appear when a horizontal surface is found."
        case .placed:
            return "Alfred is standing on the detected surface. Move your iPhone to look around him."
        case .unsupported:
            return "This iPhone does not support AR world tracking. You can still use Alfred without the tabletop view."
        case .cameraDenied:
            return "Allow camera access in Settings to use the tabletop view. Alfred remains available without it."
        case .cameraRestricted:
            return "Camera access is restricted on this device. Change the device restrictions to use the tabletop view."
        case .interrupted:
            return "The camera session was interrupted. Return to Alfred and try again."
        case .failed(let reason):
            return "The tabletop view could not start: \(reason)"
        }
    }

    var needsSettings: Bool {
        self == .cameraDenied || self == .cameraRestricted
    }

    var canRetry: Bool {
        switch self {
        case .unsupported, .cameraDenied, .cameraRestricted: return false
        default: return true
        }
    }
}

enum TableButlerRules {
    static func initialStatus(cameraPermission: TableButlerCameraPermission,
                              worldTrackingSupported: Bool) -> TableButlerStatus {
        guard worldTrackingSupported else { return .unsupported }
        switch cameraPermission {
        case .authorized: return .lookingForTable
        case .notDetermined: return .requestingCamera
        case .denied: return .cameraDenied
        case .restricted: return .cameraRestricted
        }
    }

    static let minimumSurfaceSide: Float = 0.20

    static func acceptsHorizontalSurface(width: Float, depth: Float) -> Bool {
        width >= minimumSurfaceSide && depth >= minimumSurfaceSide
    }
}

/// Builds Alfred entirely from SceneKit primitives. No downloaded model, account, or network connection is needed.
enum TableButlerFigure {
    static func make() -> SCNNode {
        let root = SCNNode()
        root.name = "alfred-table-butler"

        let dark = material(UIColor(red: 0.10, green: 0.13, blue: 0.19, alpha: 1))
        let brass = material(UIColor(red: 0.78, green: 0.61, blue: 0.31, alpha: 1))
        let ivory = material(UIColor(red: 0.91, green: 0.89, blue: 0.82, alpha: 1))
        let black = material(UIColor(red: 0.025, green: 0.03, blue: 0.045, alpha: 1))

        let plinth = SCNNode(geometry: SCNCylinder(radius: 0.105, height: 0.018))
        plinth.name = "plinth"
        plinth.geometry?.firstMaterial = brass
        plinth.position = SCNVector3(0, 0.009, 0)
        root.addChildNode(plinth)

        let shoes = SCNNode(geometry: SCNSphere(radius: 0.027))
        shoes.name = "shoes"
        shoes.geometry?.firstMaterial = black
        shoes.scale = SCNVector3(1.35, 0.55, 1.7)
        shoes.position = SCNVector3(0, 0.035, 0.018)
        root.addChildNode(shoes)

        let torso = capsule(name: "torso", radius: 0.052, height: 0.145, material: dark)
        torso.position = SCNVector3(0, 0.139, 0)
        root.addChildNode(torso)

        let shirt = SCNNode(geometry: SCNCapsule(capRadius: 0.012, height: 0.105))
        shirt.name = "shirt"
        shirt.geometry?.firstMaterial = ivory
        shirt.position = SCNVector3(0, 0.142, 0.047)
        root.addChildNode(shirt)

        let bowTie = SCNNode(geometry: SCNSphere(radius: 0.018))
        bowTie.name = "bow-tie"
        bowTie.geometry?.firstMaterial = brass
        bowTie.scale = SCNVector3(1.45, 0.55, 0.5)
        bowTie.position = SCNVector3(0, 0.205, 0.055)
        root.addChildNode(bowTie)

        let leftArm = capsule(name: "left-arm", radius: 0.018, height: 0.115, material: dark)
        leftArm.position = SCNVector3(-0.071, 0.153, 0)
        leftArm.eulerAngles.z = -0.48
        root.addChildNode(leftArm)

        let rightArm = capsule(name: "right-arm", radius: 0.018, height: 0.115, material: dark)
        rightArm.position = SCNVector3(0.071, 0.153, 0)
        rightArm.eulerAngles.z = 0.48
        root.addChildNode(rightArm)

        let head = SCNNode(geometry: SCNSphere(radius: 0.048))
        head.name = "head"
        head.geometry?.firstMaterial = ivory
        head.position = SCNVector3(0, 0.255, 0)
        root.addChildNode(head)

        let hat = SCNNode(geometry: SCNCylinder(radius: 0.052, height: 0.014))
        hat.name = "hat-brim"
        hat.geometry?.firstMaterial = black
        hat.position = SCNVector3(0, 0.300, 0)
        root.addChildNode(hat)

        let crown = SCNNode(geometry: SCNCylinder(radius: 0.034, height: 0.052))
        crown.name = "hat-crown"
        crown.geometry?.firstMaterial = dark
        crown.position = SCNVector3(0, 0.331, 0)
        root.addChildNode(crown)

        for x: Float in [-0.018, 0.018] {
            let eye = SCNNode(geometry: SCNSphere(radius: 0.0055))
            eye.name = x < 0 ? "left-eye" : "right-eye"
            eye.geometry?.firstMaterial = black
            eye.position = SCNVector3(x, 0.262, 0.044)
            root.addChildNode(eye)
        }

        return root
    }

    private static func material(_ color: UIColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.roughness.contents = 0.65
        return material
    }

    private static func capsule(name: String, radius: CGFloat, height: CGFloat,
                                material: SCNMaterial) -> SCNNode {
        let node = SCNNode(geometry: SCNCapsule(capRadius: radius, height: height))
        node.name = name
        node.geometry?.firstMaterial = material
        return node
    }
}

/// Owns one AR session. It starts only while the tabletop screen is visible and pauses when that screen closes.
@MainActor
final class TableButlerController: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    @Published private(set) var status: TableButlerStatus = .idle

    private weak var sceneView: ARSCNView?
    private var placedPlanes = Set<UUID>()

    func connect(to view: ARSCNView) {
        sceneView = view
        view.scene = SCNScene()
        view.delegate = self
        view.session.delegate = self
    }

    func start() {
        guard sceneView != nil else { return }

        let permission = TableButlerCameraPermission(AVCaptureDevice.authorizationStatus(for: .video))
        let initial = TableButlerRules.initialStatus(cameraPermission: permission,
                                                     worldTrackingSupported: ARWorldTrackingConfiguration.isSupported)
        status = initial

        switch permission {
        case .authorized:
            runTrackingSession(reset: true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard granted else {
                        self.status = .cameraDenied
                        return
                    }
                    self.runTrackingSession(reset: true)
                }
            }
        case .denied, .restricted:
            break
        }
    }

    func stop() {
        sceneView?.session.pause()
        placedPlanes.removeAll()
        status = .idle
    }

    func pauseForBackground() {
        sceneView?.session.pause()
        if status == .lookingForTable || status == .placed {
            status = .interrupted
        }
    }

    func resumeFromBackground() {
        guard status == .interrupted,
              TableButlerCameraPermission(AVCaptureDevice.authorizationStatus(for: .video)) == .authorized else { return }
        runTrackingSession(reset: false)
    }

    private func runTrackingSession(reset: Bool) {
        guard ARWorldTrackingConfiguration.isSupported else {
            status = .unsupported
            return
        }
        guard let sceneView else { return }

        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        let options: ARSession.RunOptions = reset ? [.resetTracking, .removeExistingAnchors] : []
        sceneView.session.run(configuration, options: options)
        status = .lookingForTable
    }

    func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
        placeButlerIfReady(in: node, anchor: anchor)
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        placeButlerIfReady(in: node, anchor: anchor)
    }

    private func placeButlerIfReady(in node: SCNNode, anchor: ARAnchor) {
        guard let plane = anchor as? ARPlaneAnchor,
              plane.alignment == .horizontal,
              TableButlerRules.acceptsHorizontalSurface(width: plane.extent.x, depth: plane.extent.z),
              placedPlanes.insert(anchor.identifier).inserted else { return }

        let figure = TableButlerFigure.make()
        figure.position = SCNVector3(plane.center.x, 0.012, plane.center.z)
        node.addChildNode(figure)

        DispatchQueue.main.async { [weak self] in
            self?.status = .placed
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.status = .failed(error.localizedDescription)
        }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        DispatchQueue.main.async { [weak self] in
            self?.status = .interrupted
        }
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        DispatchQueue.main.async { [weak self] in
            self?.runTrackingSession(reset: false)
        }
    }
}

private struct TableButlerCameraSurface: UIViewRepresentable {
    @ObservedObject var controller: TableButlerController

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.automaticallyUpdatesLighting = true
        controller.connect(to: view)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {}

    static func dismantleUIView(_ view: ARSCNView, coordinator: ()) {
        view.session.pause()
    }
}

/// Present this screen from the app when the owner explicitly asks Alfred to join them on the table.
struct TableButlerView: View {
    @StateObject private var controller = TableButlerController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            TableButlerCameraSurface(controller: controller)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 7) {
                Text(controller.status.title)
                    .font(.headline)
                Text(controller.status.message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.status.needsSettings {
                    Button("Open Settings") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                    .font(.headline)
                } else if controller.status.canRetry && controller.status != .idle {
                    Button("Try again") { controller.start() }
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.black.opacity(0.78))
            .foregroundColor(.white)
            .cornerRadius(16)
            .padding()
        }
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                controller.resumeFromBackground()
            case .inactive, .background:
                controller.pauseForBackground()
            @unknown default:
                controller.pauseForBackground()
            }
        }
        .accessibilityElement(children: .contain)
    }
}
