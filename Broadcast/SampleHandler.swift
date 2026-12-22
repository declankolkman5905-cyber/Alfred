import ReplayKit
import CoreImage
import CoreMedia
import ImageIO

/// Saves about one small picture per second of the screen for Alfred to look at when asked, in the folder both share
/// (ShareFolder), with a note of how the share is going. The pictures are removed when it ends.
final class SampleHandler: RPBroadcastSampleHandler {
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    // ReplayKit sends frames only when the screen changes. FrameGate decides the timing: a frame inside the 1 s
    // window is held (one at most) and written when the window ends, and while the screen is still the latest
    // picture is written again once a second.
    private struct Held {
        let pixels: CVPixelBuffer
        let orientation: CGImagePropertyOrientation?
    }
    private let folder = ShareFolder.find()
    private let io = DispatchQueue(label: "alfred.broadcast.frames")
    private let lock = NSLock()
    // Everything below is touched only under `lock`.
    private var refresher: DispatchSourceTimer?
    private var gate = FrameGate<Held>()
    /// The latest frame's JPEG, one small file's worth of memory, for the still-screen re-write.
    private var lastJPEG: Data?
    private var recent = RecentPictures()
    private var status = ShareStatus(started: Date())
    /// Since when Alfred himself is in front.
    private var alfredSince: Date?
    private var paused = false
    private var over = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let folder else {
            end(saying: "Alfred can't receive the screen on this install. Open Alfred and run the system check to see why. Screenshots still work.")
            return
        }
        lock.lock(); defer { lock.unlock() }
        folder.remove(.stop)       // an old note never stops a new share
        folder.removePictures()    // left behind if iOS closed the last one
        status = ShareStatus(started: Date())
        alfredSince = folder.front(now: Date())   // the first picture may come before the first tick, and it shows Alfred himself
        folder.write(status)
        let timer = DispatchSource.makeTimerSource(queue: io)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        refresher = timer
        timer.resume()
    }

    override func broadcastPaused() {
        lock.lock(); defer { lock.unlock() }
        guard !over else { return }
        paused = true
        forget()
        folder?.write(status)
    }
    override func broadcastResumed() { lock.lock(); resume(); lock.unlock() }
    override func broadcastFinished() { finish() }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var orientation: CGImagePropertyOrientation?
        if let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
            orientation = CGImagePropertyOrientation(rawValue: raw.uint32Value)
        }
        lock.lock(); defer { lock.unlock() }
        guard !over else { return }
        resume()   // a frame is proof enough
        let now = Date()
        status.changed = now
        if let frame = gate.receive(Held(pixels: pixels, orientation: orientation), at: now) { writeNew(frame, at: now) }
    }

    // MARK: with `lock` held

    /// Encodes `frame` and saves it.
    private func writeNew(_ frame: Held, at now: Date) {
        autoreleasepool {
            lastJPEG = nil   // if this fails, an older picture is not passed off as this one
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
            save(data, at: now)
        }
    }

    private func save(_ data: Data, at now: Date) {
        guard folder?.write(data, .screen) == true else { return }
        status.saved = now
        if alfredSince == nil {
            recent.add(data, at: now)
            status.other = now
        }
    }

    /// When Alfred comes to the front, puts the pictures from before that aside; when he leaves, removes them.
    private func watchAlfred(_ folder: ShareFolder, at now: Date) {
        let since = folder.front(now: now)
        guard since != alfredSince else { return }
        alfredSince = since
        (status.before, status.earlier) = (nil, nil)
        if let since, let was = recent.before(since) {
            if folder.write(was.last.jpeg, .before) { status.before = was.last.at }
            if let e = was.earlier, folder.write(e.jpeg, .earlier) { status.earlier = e.at }
        }
        if status.before == nil { folder.remove(.before) }
        if status.earlier == nil { folder.remove(.earlier) }
        folder.write(status)
    }

    private func resume() {
        guard paused, !over else { return }
        paused = false
        gate.resume()
    }

    /// No picture from before a pause or the end is kept anywhere.
    private func forget() {
        gate.halt()
        lastJPEG = nil
        recent.clear()
        (status.saved, status.changed, status.other, status.before, status.earlier) = (nil, nil, nil, nil, nil)
        folder?.removePictures()
    }

    // MARK: the timer and the end

    private func tick() {
        guard let folder else { return }
        if folder.stopAsked { end(saying: "Screen sharing has ended, as you asked."); return }
        lock.lock(); defer { lock.unlock() }
        guard !over else { return }
        let now = Date()
        watchAlfred(folder, at: now)
        switch gate.tick(at: now) {
        case .none: break
        case .write(let frame): writeNew(frame, at: now)   // `frame` is released when this returns
        case .rewriteLatest: if let data = lastJPEG { save(data, at: now) }
        }
        if abs(now.timeIntervalSince(status.alive)) >= 1 {
            status.alive = now
            folder.write(status)
        }
    }

    /// The share is over, whoever ended it: the pictures and the stop note go, the status stays.
    private func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !over else { return }
        over = true
        forget()
        status.ended = Date()
        folder?.write(status)
        folder?.remove(.stop)
        refresher?.cancel()
    }

    /// Ends the share from here; iOS shows the owner the sentence. Not under `lock`: iOS may call back at once.
    private func end(saying line: String) {
        finish()
        finishBroadcastWithError(NSError(domain: "Alfred", code: 1, userInfo: [NSLocalizedDescriptionKey: line, NSLocalizedFailureReasonErrorKey: line]))
    }
}
