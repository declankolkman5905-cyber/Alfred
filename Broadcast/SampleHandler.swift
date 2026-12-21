import ReplayKit
import CoreImage
import UIKit
import CoreMedia
import ImageIO

/// Saves about one small frame per second of your screen for Jarvis to look at when you ask.
final class SampleHandler: RPBroadcastSampleHandler {
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    // ReplayKit sends frames only when the screen changes, and Jarvis reads a frame's age from
    // screen.jpg's modification date (SharedScreen.isLive, PilotController.readFrame). FrameGate decides
    // the timing: a frame inside the 1 s window is held (one at most) and written when the window ends,
    // and while the screen is still the latest frame is written again once a second.
    // `gate` and `lastJPEG` are touched only under `lock`.
    private struct Held {
        let pixels: CVPixelBuffer
        let orientation: CGImagePropertyOrientation?
    }
    private let lock = NSLock()
    private var gate = FrameGate<Held>()
    /// The latest frame's JPEG, one small file's worth of memory, for the still-screen re-write.
    private var lastJPEG: Data?
    private let io = DispatchQueue(label: "jarvis.broadcast.frames")
    private var refresher: DispatchSourceTimer?

    private lazy var target: URL? = {
        let base = "group.com.myjarvis.app"
        var candidates: [String] = []
        if let alt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] { candidates += alt }
        for part in (Bundle.main.bundleIdentifier ?? "").split(separator: ".")
        where part.count == 10 && part.allSatisfy({ $0.isUppercase || $0.isNumber }) {
            candidates.append(base + "." + part)
        }
        candidates.append(base)
        for g in candidates {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) {
                return u.appendingPathComponent("screen.jpg")
            }
        }
        return nil
    }()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        if target == nil {
            finishBroadcastWithError(NSError(domain: "Jarvis", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Jarvis can't receive the screen on this install. Screenshots still work."
            ]))
            return
        }
        startRefreshing()
    }

    override func broadcastPaused() { halt() }
    override func broadcastResumed() { resume() }
    override func broadcastFinished() { halt() }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let url = target,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var orientation: CGImagePropertyOrientation?
        if let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
            orientation = CGImagePropertyOrientation(rawValue: raw.uint32Value)
        }
        lock.lock(); defer { lock.unlock() }
        if let frame = gate.receive(Held(pixels: pixels, orientation: orientation), at: Date()) {
            writeNew(frame, to: url)
        }
    }

    /// Encodes `frame` and saves it. Called with `lock` held, so writes never land out of order.
    private func writeNew(_ frame: Held, to url: URL) {
        autoreleasepool {
            var image = CIImage(cvPixelBuffer: frame.pixels)
            if let orientation = frame.orientation { image = image.oriented(orientation) }
            let longest = max(image.extent.width, image.extent.height, 1)
            let scale = min(1, 1280 / longest)
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let data = ciContext.jpegRepresentation(of: image, colorSpace: cs,
                                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.55])
            else { return }
            lastJPEG = data
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The timer: writes the held frame when its window ends, or the latest frame again if still.
    private func tick() {
        guard let url = target else { return }
        lock.lock(); defer { lock.unlock() }
        switch gate.tick(at: Date()) {
        case .none: break
        case .write(let frame): writeNew(frame, to: url)   // `frame` is released when this returns
        case .rewriteLatest:
            if let data = lastJPEG { try? data.write(to: url, options: .atomic) }
        }
    }

    private func startRefreshing() {
        io.async { [weak self] in
            guard let self, self.refresher == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.io)
            timer.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.refresher = timer
            timer.resume()
        }
    }

    /// On pause and finish: no more writes, and the held pixel buffer and kept JPEG are dropped, so a
    /// resumed broadcast never presents a frame from before the pause as fresh.
    private func halt() {
        lock.lock()
        gate.halt()
        lastJPEG = nil
        lock.unlock()
        io.async {
            self.refresher?.cancel()
            self.refresher = nil
        }
    }

    private func resume() {
        lock.lock(); gate.resume(); lock.unlock()
        startRefreshing()
    }
}
