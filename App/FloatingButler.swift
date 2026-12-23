import AVKit
import CoreMedia
import SwiftUI
import UIKit

/// The butler in a small Picture in Picture window that stays over other apps. It knows nothing about the assistant:
/// the app sets the closures and calls refresh() when something changes.
@MainActor
final class FloatingButler: NSObject, ObservableObject {
    static let shared = FloatingButler()
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// The window is on the screen.
    @Published private(set) var isUp = false

    var scene: () -> FloatingScene = { FloatingScene() }
    /// The owner switched it on and there is a reason to float.
    var wanted: () -> Bool = { false }
    /// The pause button in the window, or its X while the app is not in front.
    var onStop: () -> Void = {}
    var onReturn: () -> Void = {}

    private var controller: AVPictureInPictureController?
    private var layer: AVSampleBufferDisplayLayer?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "floating.butler.frames", qos: .userInitiated)
    private let frames = FloatingFrames()
    private var drawing = false
    private var shown = FloatingScene()
    private var changedAt = CACurrentMediaTime()
    private var closing = false
    /// Since when the window is up without a reason.
    private var idleSince: CFTimeInterval?
    private var restoring = false

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        guard controller == nil, Self.isSupported else { return }
        self.layer = layer
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let made = AVPictureInPictureController(contentSource: source)
        made.delegate = self
        made.requiresLinearPlayback = true
        controller = made
        refresh()
    }

    func refresh() {
        let want = wanted()
        controller?.canStartPictureInPictureAutomaticallyFromInline = want
        guard layer != nil, let interval = FloatingRules.interval(wanted: want, isUp: isUp) else {
            timer?.invalidate()
            timer = nil
            return
        }
        if timer?.timeInterval != interval {
            timer?.invalidate()
            let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // .common, so scrolling does not freeze him.
            RunLoop.main.add(next, forMode: .common)
            timer = next
        }
        // The automatic start needs a picture already in the layer.
        tick()
    }

    /// Stops the window without telling the app the owner stopped it.
    func close() {
        guard let controller, isUp || controller.isPictureInPictureActive else { return }
        closing = true
        controller.stopPictureInPicture()
    }

    private func tick() {
        guard !drawing, let renderer = layer?.sampleBufferRenderer else { return }
        let now = CACurrentMediaTime()
        if isUp && !wanted() {
            // Not at once: the microphone rests while he speaks, and iOS starts no window from the background.
            if now - (idleSince ?? now) > FloatingRules.linger { idleSince = nil; close(); return }
            idleSince = idleSince ?? now
        } else { idleSince = nil }
        let value = scene()
        if value.target != shown.target || value.caption != shown.caption { changedAt = now }
        shown = value
        let since = now - changedAt
        drawing = true
        queue.async { [weak self, frames] in
            if let buffer = frames.frame(value, time: now, since: since), let sample = FloatingFrames.sample(buffer) {
                if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
                renderer.enqueue(sample)
            }
            DispatchQueue.main.async { self?.drawing = false }
        }
    }

    private func started() {
        isUp = true
        refresh()
    }

    private func stopped() {
        let byOwner = FloatingRules.closedByOwner(ours: closing, restoring: restoring,
                                                  active: UIApplication.shared.applicationState == .active)
        closing = false
        restoring = false
        isUp = false
        if byOwner { onStop() }
        refresh()
    }
}

// AVKit calls these on the main thread.
extension FloatingButler: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            closing = false
            restoring = false
            started()
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { started() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated {
            isUp = false
            refresh()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { stopped() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            restoring = true
            onReturn()
        }
        completionHandler(true)
    }
}

// A live picture: it has no end and cannot be skipped.
extension FloatingButler: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if !playing { MainActor.assumeIsolated { onStop() } }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

enum FloatingRules {
    /// Seconds the window stays when nothing needs it any more.
    static let linger: TimeInterval = 20

    /// Seconds between frames, nil for none. In front, one a second keeps a picture ready for the automatic start.
    static func interval(wanted: Bool, isUp: Bool) -> TimeInterval? {
        if isUp { return 1.0 / 12 }
        return wanted ? 1 : nil
    }

    /// The window went away and neither the app nor the return button did it.
    static func closedByOwner(ours: Bool, restoring: Bool, active: Bool) -> Bool {
        !ours && !restoring && !active
    }
}

/// Makes the frames. Used from one queue at a time, and draws on the CPU only: the app is in the background.
final class FloatingFrames: @unchecked Sendable {
    private var pool: CVPixelBufferPool?
    private var pictures: [String: CGImage] = [:]
    private let surfaces: Bool

    /// Without IOSurface only for tests on a Mac with no system services.
    init(surfaces: Bool = true) { self.surfaces = surfaces }

    func frame(_ scene: FloatingScene, time: Double, since: Double) -> CVPixelBuffer? {
        let width = Int(FloatingPicture.size.width), height = Int(FloatingPicture.size.height)
        if pool == nil {
            var attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
            ]
            if surfaces { attributes[kCVPixelBufferIOSurfacePropertiesKey] = [String: Any]() }
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        FloatingPicture.draw(scene, time: time, since: since, in: ctx, art: picture)
        return buffer
    }

    private func picture(_ name: String) -> CGImage? {
        if let kept = pictures[name] { return kept }
        let image = UIImage(named: "butler-\(name)")
        let decoded = image?.preparingForDisplay()?.cgImage ?? image?.cgImage
        pictures[name] = decoded
        return decoded
    }

    static func sample(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample, let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(list) > 0 else { return nil }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        return sample
    }
}

/// Where the window starts from: iOS only floats a layer that is on the screen. Keep it in one place in the view tree.
struct FloatingHost: UIViewRepresentable {
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        if let layer = view.layer as? AVSampleBufferDisplayLayer {
            layer.videoGravity = .resizeAspect
            FloatingButler.shared.attach(layer)
        }
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {}
}
