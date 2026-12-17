import Foundation
import AVFoundation
import Speech
import Combine

/// Always-on listening for your assistant's names, command capture, and speech output.
final class VoiceEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Mode { case off, wake, command, speaking, busy }

    @Published var level: Float = 0
    @Published var heard = ""
    @Published var isRunning = false
    @Published var problem = ""
    private(set) var mode: Mode = .off

    var onWake: (() -> Void)?
    var onCommand: ((String) -> Void)?
    var onSilence: (() -> Void)?

    private var engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let synth = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var accepting = false
    private var tapInstalled = false
    private var generation = 0
    private var wakeOffset = 0
    private var commandText = ""
    private var silenceTimer: Timer?
    private var recycleTimer: Timer?
    private var speakDone: (() -> Void)?
    private var levelTick = 0

    override init() {
        super.init()
        synth.delegate = self
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(mediaReset(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    static func requestPermissions(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async { done(status == .authorized && granted) }
            }
        }
    }

    private func configureSession() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
        try s.setActive(true)
    }

    /// Starts the microphone. If "always listen" is on, it waits for one of your wake words.
    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        do {
            try configureSession()
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: Settings.shared.language)) ?? SFSpeechRecognizer()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { problem = "No microphone available."; return false }
            if !tapInstalled {
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.feed(buffer) }
                tapInstalled = true
            }
            engine.prepare()
            try engine.start()
            isRunning = true
            problem = ""
            if Settings.shared.alwaysListen { resume() }
            return true
        } catch {
            problem = "Microphone error: \(error.localizedDescription)"
            return false
        }
    }

    func stop() {
        stopTask()
        synth.stopSpeaking(at: .immediate)
        engine.stop()
        isRunning = false
        mode = .off
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Goes back to waiting for a wake word (or stops the mic if always-listen is off).
    func resume() {
        guard isRunning else { mode = .off; return }
        if Settings.shared.alwaysListen {
            mode = .wake
            heard = ""
            startTask()
        } else {
            stop()
        }
    }

    /// Push-to-talk, follow-up questions, and "Jarvis?" with nothing after it.
    func listenForCommand(timeout: TimeInterval = 7) {
        guard start() else { return }
        synth.stopSpeaking(at: .immediate)
        mode = .command
        wakeOffset = 0
        commandText = ""
        heard = ""
        startTask()
        armSilence(timeout)
    }

    // MARK: audio in
    private func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let req = accepting ? request : nil
        lock.unlock()
        req?.append(buffer)
        levelTick += 1
        guard levelTick % 3 == 0, let ch = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        var sum: Float = 0
        var i = 0
        while i < n { sum += ch[i] * ch[i]; i += 4 }
        let rms = sqrt(sum / Float(max(1, n / 4)))
        let lvl = min(1, rms * 14)
        DispatchQueue.main.async { self.level = self.level * 0.5 + lvl * 0.5 }
    }

    private func startTask() {
        stopTask()
        guard let rec = recognizer, rec.isAvailable else { scheduleRestart(2); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        } else if mode == .wake {
            problem = "This iPhone can't recognize speech offline, so always-listening is paused to keep your audio private. Use the Talk button or Siri."
            stop()
            return
        }
        req.taskHint = .dictation
        req.contextualStrings = Settings.shared.wakeList + [Settings.shared.name]
        lock.lock(); request = req; accepting = true; lock.unlock()
        generation += 1
        let gen = generation
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result, error, gen) }
        }
        recycleTimer?.invalidate()
        recycleTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            guard let self = self, self.mode == .wake else { return }
            self.startTask()
        }
    }

    private func stopTask() {
        lock.lock(); accepting = false; let req = request; request = nil; lock.unlock()
        req?.endAudio()
        task?.cancel()
        task = nil
        silenceTimer?.invalidate()
        recycleTimer?.invalidate()
    }

    private func scheduleRestart(_ delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.mode == .wake, self.isRunning else { return }
            self.startTask()
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, _ gen: Int) {
        guard gen == generation else { return }
        if let r = result {
            let text = r.bestTranscription.formattedString
            heard = text
            switch mode {
            case .wake:
                if let end = wakeMatchEnd(text) {
                    wakeOffset = end
                    mode = .command
                    commandText = after(text, end)
                    onWake?()
                    armSilence(commandText.isEmpty ? 2.5 : 1.4)
                } else if text.count > 220 {
                    startTask()
                    return
                }
            case .command:
                if let end = wakeMatchEnd(text) { wakeOffset = end }
                commandText = after(text, wakeOffset)
                armSilence(commandText.isEmpty ? 2.5 : 1.4)
            default:
                break
            }
            if r.isFinal {
                if mode == .command { finishCommand() } else if mode == .wake { scheduleRestart(0.2) }
            }
        } else if error != nil {
            if mode == .command { finishCommand() } else if mode == .wake { scheduleRestart(1.0) }
        }
    }

    private func after(_ text: String, _ utf16Offset: Int) -> String {
        let ns = text as NSString
        let tail = ns.substring(from: min(utf16Offset, ns.length))
        return tail.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private func variants() -> [String] {
        var out: [String] = []
        let aliases: [String: [String]] = ["jarvis": ["jervis", "jarvas", "jarves"], "ultron": ["altron", "ultran", "ultra on", "all tron"]]
        for w in Settings.shared.wakeList + [Settings.shared.name.lowercased()] {
            out.append(w)
            out += aliases[w] ?? []
        }
        return Array(Set(out)).filter { !$0.isEmpty }
    }

    /// Where the last spoken wake word ends (UTF-16 offset), if any.
    private func wakeMatchEnd(_ text: String) -> Int? {
        let lower = text.lowercased()
        let ns = lower as NSString
        var best: Int?
        for w in variants() {
            guard let re = try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: w) + "\\b"),
                  let m = re.matches(in: lower, range: NSRange(location: 0, length: ns.length)).last else { continue }
            let end = m.range.location + m.range.length
            if best == nil || end > best! { best = end }
        }
        return best
    }

    private func armSilence(_ t: TimeInterval) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: t, repeats: false) { [weak self] _ in self?.finishCommand() }
    }

    private func finishCommand() {
        guard mode == .command else { return }
        let cmd = commandText.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        stopTask()
        mode = .busy
        if cmd.isEmpty { onSilence?() } else { onCommand?(cmd) }
    }

    // MARK: audio out
    func speak(_ text: String, then done: (() -> Void)? = nil) {
        stopTask()
        if !isRunning { try? configureSession() }
        mode = .speaking
        speakDone = done
        let u = AVSpeechUtterance(string: text)
        let s = Settings.shared
        if !s.voiceID.isEmpty, let v = AVSpeechSynthesisVoice(identifier: s.voiceID) {
            u.voice = v
        } else {
            u.voice = AVSpeechSynthesisVoice(language: s.language.hasPrefix("en") ? "en-GB" : s.language)
        }
        u.rate = Float(s.speechRate)
        u.pitchMultiplier = 0.95
        synth.speak(u)
    }

    func stopSpeaking() { synth.stopSpeaking(at: .immediate) }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.afterSpeech() }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.afterSpeech() }
    }
    private func afterSpeech() {
        guard mode == .speaking else { return }
        let done = speakDone
        speakDone = nil
        mode = .busy
        if let d = done { d() } else { resume() }
    }

    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(String(Settings.shared.language.prefix(2))) }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    // MARK: interruptions (calls, Siri, other apps)
    @objc private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        DispatchQueue.main.async {
            if type == .began {
                self.stopTask()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.restartEngine() }
            }
        }
    }
    @objc private func mediaReset(_ n: Notification) {
        DispatchQueue.main.async {
            self.engine = AVAudioEngine()
            self.tapInstalled = false
            self.restartEngine()
        }
    }
    func restartEngine() {
        let wasOn = isRunning || Settings.shared.alwaysListen
        stopTask()
        engine.stop()
        isRunning = false
        mode = .off
        if wasOn { start() }
    }
}
