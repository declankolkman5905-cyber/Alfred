import AVFoundation
import XCTest
@testable import Jarvis

@MainActor final class SpeechGateTests: XCTestCase {
    private func play(_ gate: inout SpeechGate, _ rms: Float, _ seconds: Double) -> Bool {
        var open = false
        for _ in 0..<Int((seconds * 10).rounded()) { open = gate.hears(rms, for: 0.1) }
        return open
    }

    func testAVoiceOpensItAndThreeQuietSecondsCloseIt() {
        var gate = SpeechGate()
        XCTAssertFalse(play(&gate, 0.0006, 20), "a quiet room")
        XCTAssertTrue(play(&gate, 0.006, 0.1), "a soft voice, at once")
        XCTAssertTrue(play(&gate, 0.0006, 2), "a pause between words")
        XCTAssertFalse(play(&gate, 0.0006, 1.2))
    }

    func testAHumIsLearnedAndAVoiceStillComesThrough() {
        var gate = SpeechGate()
        XCTAssertFalse(play(&gate, 0.008, 60), "a fan")
        XCTAssertTrue(play(&gate, 0.03, 0.1))
        var loud = SpeechGate()
        XCTAssertTrue(play(&loud, 0.1, 120), "too loud to tell: he listens")
    }

    func testSpeechRecognitionRestsUntilSomeoneMayBeTalking() async throws {
        let voice = VoiceEngine(), was = Settings.shared.alwaysListen
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        func play(_ rms: Float, _ seconds: Double) async throws {
            for _ in 0..<Int((seconds * 10).rounded()) {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
                buffer.frameLength = 4_800
                for i in 0..<4_800 { buffer.floatChannelData![0][i] = rms }
                voice.feed(buffer)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Settings.shared.alwaysListen = true
        voice.isRunning = true
        defer { voice.isRunning = false; voice.resume(); Settings.shared.alwaysListen = was }
        voice.resume()
        XCTAssertTrue(voice.isResting)
        try await play(0.0005, 4)
        XCTAssertTrue(voice.isResting, "nobody talks")
        let kept = voice.before.reduce(0) { $0 + $1.seconds }
        XCTAssertTrue(kept > 0.85 && kept < 1.05, "one second is kept, not more: \(kept)")
        try await play(0.02, 0.2)
        XCTAssertFalse(voice.isResting, "someone talks")
        try await play(0.0005, 3.2)
        XCTAssertTrue(voice.isResting, "quiet again")
    }

    func testWordsAreNotShownBeforeHisNameIsSaid() {
        let voice = VoiceEngine(), was = Settings.shared.alwaysListen
        defer { voice.isRunning = false; voice.resume(); Settings.shared.alwaysListen = was }
        Settings.shared.alwaysListen = true
        voice.isRunning = true
        voice.resume()
        // Someone talking to another person: nothing shows.
        XCTAssertEqual(voice.takeTranscript("hello there, how are you"), .none)
        XCTAssertEqual(voice.heard, "")
        // His name is said: only the command shows, and it goes on updating.
        XCTAssertEqual(voice.takeTranscript("hello there Alfred what time is it"), .woke)
        XCTAssertEqual(voice.mode, .command)
        XCTAssertEqual(voice.heard, "what time is it")
        XCTAssertEqual(voice.takeTranscript("hello there Alfred what time is it now"), .command)
        XCTAssertEqual(voice.heard, "what time is it now")
    }

    func testARevisedTranscriptKeepsTheStartOfTheCommand() {
        let voice = VoiceEngine(), was = Settings.shared.alwaysListen
        defer { voice.isRunning = false; voice.resume(); Settings.shared.alwaysListen = was }
        Settings.shared.alwaysListen = true
        voice.isRunning = true
        voice.resume()
        // The recognizer adds words before his name: the command start moves with them instead of cutting words.
        XCTAssertEqual(voice.takeTranscript("hello there Alfred what time is it"), .woke)
        XCTAssertEqual(voice.heard, "what time is it")
        XCTAssertEqual(voice.takeTranscript("okay hello there Alfred what time is it now"), .command)
        XCTAssertEqual(voice.heard, "what time is it now")
        // His name said again inside the command must not reset or cut what was said.
        voice.resume()
        XCTAssertEqual(voice.takeTranscript("hello there Alfred what did Alfred say"), .woke)
        XCTAssertEqual(voice.heard, "what did Alfred say")
        XCTAssertEqual(voice.takeTranscript("hello there Alfred call Alfred Smith"), .command)
        XCTAssertEqual(voice.heard, "call Alfred Smith")
    }

    func testAStartThatFailsIsTriedAgainWithGrowingGaps() {
        let delays = VoiceEngine.retryDelays
        XCTAssertTrue(delays.count >= 3)
        XCTAssertEqual(delays.first, 1, "a call can keep the session busy for a moment")
        XCTAssertTrue(zip(delays, delays.dropFirst()).allSatisfy { $0 <= $1 }, "never faster than before")
    }
}
