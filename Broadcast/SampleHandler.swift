import ReplayKit
import CoreImage
import UIKit
import CoreMedia
import ImageIO

/// Saves about one small frame per second of your screen for Jarvis to look at when you ask.
final class SampleHandler: RPBroadcastSampleHandler {
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var lastWrite = Date.distantPast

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
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              Date().timeIntervalSince(lastWrite) > 1.0,
              let url = target,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastWrite = Date()
        autoreleasepool {
            var image = CIImage(cvPixelBuffer: pixels)
            if let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
               let orientation = CGImagePropertyOrientation(rawValue: raw.uint32Value) {
                image = image.oriented(orientation)
            }
            let longest = max(image.extent.width, image.extent.height, 1)
            let scale = min(1, 1280 / longest)
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let data = ciContext.jpegRepresentation(of: image, colorSpace: cs,
                                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.55])
            else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
