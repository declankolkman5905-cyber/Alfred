import Foundation
import AVFoundation
import Speech
import Combine
import SwiftUI
import CryptoKit

/// Always-on listening for your assistant's names, command capture, and speech output.
final class VoiceEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    enum Mode { case off, wake, command, speaking, busy }

    @Published var level: Float = 0
    @Published var heard = ""
    @Published var isRunning = false
    @Published var problem = ""
    private(set) var mode: Mode = .off
    /// The wake word (as listed in Settings) that started the current turn; nil for push-to-talk and follow-ups.
    var wakeWord: String?

    var onWake: (() -> Void)?
    var onCommand: ((String) -> Void)?
    var onSilence: (() -> Void)?

    private var engine = AVAudioEngine()
    private var keepAliveEngine: AVAudioEngine?
    private var keepAliveObservers: [NSObjectProtocol] = []
    private var keepAliveWanted = false
    private var keepAliveRetry: DispatchWorkItem?
    private var keepAliveTries = 0
    /// Gaps between tries to restart the silent audio that keeps the app awake in the background.
    static let keepAliveDelays: [TimeInterval] = [1, 2, 4, 8, 15, 15, 15, 15, 15, 15]
    /// A start that failed (a call just ended, the hardware changed) is tried again later.
    private var retryWork: DispatchWorkItem?
    private var retryTries = 0
    /// Always-listening stopped on purpose because this iPhone can't recognize speech on the device.
    private var privacyPaused = false
    /// How long to wait before each new try after a call or a hardware change; about two minutes in all.
    static let retryDelays: [TimeInterval] = [1, 2, 4, 8, 15, 15, 15, 15, 15, 15, 15, 15]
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
    /// The iPhone-voice utterance being spoken now; callbacks about any other one are stale.
    private var current: AVSpeechUtterance?
    /// The automatic (butler) voice's id, looked up at the start and again when installed voices change; nil until then.
    private var butlerID: String?
    struct WantedVoice: Equatable, Sendable { var ids: [String]; var language: String }
    /// The voice used last, so only the first sentence after a change has to look it up.
    private var found: (wanted: WantedVoice, voice: AVSpeechSynthesisVoice?)?
    /// The utterance given to iOS; one still waiting for its voice is not silent by mistake.
    private var handedOver: AVSpeechUtterance?
    private static let lookups = DispatchQueue(label: "alfred.voices", qos: .userInitiated)
    /// Swapped for a stand-in in tests.
    static var findVoice: (WantedVoice) -> AVSpeechSynthesisVoice? = realVoice
    static let realVoice: (WantedVoice) -> AVSpeechSynthesisVoice? = { w in
        w.ids.lazy.compactMap { AVSpeechSynthesisVoice(identifier: $0) }.first ?? AVSpeechSynthesisVoice(language: w.language)
    }
    /// For tests: speaks in place of the iPhone's voice.
    var speaker: ((AVSpeechUtterance) -> Void)?
    /// Tests: false is an iPhone without a usable microphone. A simulated one always seems to have one.
    var microphone = true
    /// How long a text may take at most, in the slowest voice and with a cloud voice to fetch first.
    static let usualLongest: (String) -> Double = { 20 + cloudDeadline + 0.25 * Double($0.count) }
    /// Swapped for a stand-in in tests.
    var longest = VoiceEngine.usualLongest
    private var speechWatch: Task<Void, Never>?
    private var levelTick = 0
    private var player: AVAudioPlayer?
    private var cloudTask: Task<Void, Never>?
    private var cloudToken = 0
    /// The reply the cloud player is speaking, so a decode error can repeat it with the iPhone voice.
    private var cloudReply: (text: String, provider: CloudProvider)?
    /// Overall limit for fetching cloud audio. URLRequest's timeout only limits idle time.
    private static let cloudDeadline: Double = 10

    override init() {
        super.init()
        synth.delegate = self
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(routeChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(mediaReset(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        nc.addObserver(self, selector: #selector(engineChanged(_:)), name: .AVAudioEngineConfigurationChange, object: nil)
        nc.addObserver(self, selector: #selector(voicesChanged), name: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil)
        findButler()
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

    /// The microphone is meant to be on, and its audio engine is really running.
    var isListening: Bool { isRunning && engine.isRunning }

    /// Starts the microphone. If "always listen" is on, it waits for one of your wake words.
    /// `forCommand`: a question follows at once. Waiting for a wake word first would switch the microphone off
    /// again on a phone that can't recognize speech offline.
    @discardableResult
    func start(forCommand: Bool = false) -> Bool {
        if isRunning && engine.isRunning { return true }
        if isRunning {
            // The iPhone stopped the engine without telling him (not every stop sends a notification).
            stopTask()
            rebuildEngine()
            isRunning = false
            mode = .off
        }
        guard microphone else { problem = "No microphone available."; return false }
        privacyPaused = false
        do {
            try configureSession()
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: Settings.shared.language)) ?? SFSpeechRecognizer()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                problem = "No microphone available."
                failed(forCommand)
                return false
            }
            if !tapInstalled {
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.feed(buffer) }
                tapInstalled = true
            }
            engine.prepare()
            try engine.start()
            isRunning = true
            problem = ""
            cancelRetries()
            if Settings.shared.alwaysListen && !forCommand && mode != .speaking { resume() }   // speech resumes it when it ends
            return true
        } catch {
            problem = "Microphone error: \(error.localizedDescription)"
            failed(forCommand)
            return false
        }
    }

    /// A fresh engine and tap: after a hardware change or a failed start the old one may never work again.
    private func rebuildEngine() {
        engine.stop()
        engine = AVAudioEngine()
        tapInstalled = false
    }

    /// Clears the way for a new try and, for always-listening, tries again later. During a call iOS refuses the session.
    private func failed(_ forCommand: Bool) {
        rebuildEngine()
        isRunning = false
        mode = .off
        guard Settings.shared.alwaysListen, !forCommand, !privacyPaused, retryTries < Self.retryDelays.count else { return }
        let delay = Self.retryDelays[retryTries]
        retryTries += 1
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isRunning, Settings.shared.alwaysListen, !self.privacyPaused else { return }
            self.retryWork = nil
            if self.start() {
                MainActor.assumeIsolated { Assistant.shared.voiceSettled() }
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelRetries() {
        retryWork?.cancel()
        retryWork = nil
        retryTries = 0
    }

    func stop() {
        cancelRetries()
        abandonSpeech()
        stopTask()
        synth.stopSpeaking(at: .immediate)
        stopCloud()
        engine.stop()
        isRunning = false
        level = 0
        mode = .off
        // A pilot run's keep-alive still needs the session active, even while it is being restarted.
        if !keepAliveWanted {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: keep-alive (screen pilot)
    /// Keeps the app running in the background (UIBackgroundModes audio) without the microphone, by playing silence.
    /// A call, a hardware change or a failed start is recovered, so a run in another app (or behind the Lock Screen) goes on.
    func beginKeepAlive() {
        guard !keepAliveWanted else { return }
        keepAliveWanted = true
        keepAliveTries = 0
        let nc = NotificationCenter.default
        keepAliveObservers = [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
                guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self?.restartKeepAlive(after: 0.2)
            },
            nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] notification in
                guard let self, let changed = notification.object as? AVAudioEngine, changed === self.keepAliveEngine else { return }
                self.restartKeepAlive(after: 0.2)
            },
            nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                self?.restartKeepAlive(after: 0.2)
            }
        ]
        if !startKeepAlive() { retryKeepAlive() }
    }

    /// Builds the engine that plays silence. A fresh one each time: after a hardware change the old one may never work again.
    private func makeKeepAliveEngine() -> AVAudioEngine {
        let kaEngine = AVAudioEngine()
        let sourceNode = AVAudioSourceNode { _, _, _, audioBufferList -> OSStatus in
            let count = Int(audioBufferList.pointee.mNumberBuffers)
            withUnsafeMutablePointer(to: &audioBufferList.pointee.mBuffers) { first in
                // mBuffers is a C flexible array: `count` AudioBuffers start at its address.
                for i in 0..<count {
                    let buffer = UnsafeMutableRawPointer(first).assumingMemoryBound(to: AudioBuffer.self)[i]
                    if let mData = buffer.mData { memset(mData, 0, Int(buffer.mDataByteSize)) }
                }
            }
            return noErr
        }
        kaEngine.attach(sourceNode)
        kaEngine.connect(sourceNode, to: kaEngine.mainMixerNode, format: kaEngine.mainMixerNode.outputFormat(forBus: 0))
        kaEngine.prepare()
        return kaEngine
    }

    private func startKeepAlive() -> Bool {
        do {
            try configureSession()
        } catch {
            problem = "Audio session error: \(error.localizedDescription)"
            return false
        }
        let kaEngine = makeKeepAliveEngine()
        do {
            try kaEngine.start()
        } catch {
            problem = "Keep-alive error: \(error.localizedDescription)"
            return false
        }
        keepAliveRetry?.cancel()
        keepAliveRetry = nil
        keepAliveTries = 0
        keepAliveEngine = kaEngine
        return true
    }

    /// Throws away the stopped engine and starts a new one, now or a little later.
    private func restartKeepAlive(after delay: TimeInterval) {
        guard keepAliveWanted else { return }
        keepAliveEngine?.stop()
        keepAliveEngine = nil
        keepAliveRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.keepAliveWanted else { return }
            self.keepAliveRetry = nil
            if !self.startKeepAlive() { self.retryKeepAlive() }
        }
        keepAliveRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func retryKeepAlive() {
        guard keepAliveWanted, keepAliveTries < Self.keepAliveDelays.count else { return }
        let delay = Self.keepAliveDelays[keepAliveTries]
        keepAliveTries += 1
        restartKeepAlive(after: delay)
    }

    func endKeepAlive() {
        guard keepAliveWanted || keepAliveEngine != nil || !keepAliveObservers.isEmpty else { return }
        keepAliveWanted = false
        keepAliveRetry?.cancel()
        keepAliveRetry = nil
        keepAliveTries = 0
        keepAliveObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keepAliveObservers = []
        keepAliveEngine?.stop()
        keepAliveEngine = nil
        if !isRunning {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Goes back to waiting for a wake word (or stops the mic if always-listen is off).
    func resume() {
        if isRunning && !engine.isRunning {
            // iOS stopped the engine quietly: build a new one before waiting for the name.
            stopTask()
            rebuildEngine()
            isRunning = false
            start()
            return
        }
        guard isRunning else { mode = .off; return }
        if Settings.shared.alwaysListen {
            mode = .wake
            rest()
        } else {
            stop()
        }
    }

    /// Another app plays music, a film or directions.
    var musicPlays: () -> Bool = { AVAudioSession.sharedInstance().isOtherAudioPlaying }

    /// Push-to-talk, follow-up questions, and "Jarvis?" with nothing after it.
    func listenForCommand(timeout: TimeInterval = 7) {
        guard start(forCommand: true) else { return }
        synth.stopSpeaking(at: .immediate)
        stopCloud()
        mode = .command
        wakeWord = nil
        wakeOffset = 0
        commandText = ""
        heard = ""
        startTask()
        armSilence(timeout)
    }

    // MARK: audio in
    private var gate = SpeechGate()
    private var resting = false
    /// The last second of sound while nothing is recognized, in memory only, so that "Alfred" is not cut off at the start.
    private(set) var before: [(buffer: AVAudioPCMBuffer, seconds: Double)] = []
    /// He waits for his name with speech recognition off.
    var isResting: Bool { lock.lock(); defer { lock.unlock() }; return resting }

    func feed(_ buffer: AVAudioPCMBuffer) {
        let rms = Self.loudness(buffer), seconds = Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
        lock.lock()
        let was = gate.open, talking = gate.hears(rms ?? 1, for: seconds)
        let req = accepting ? request : nil
        if req == nil, let kept = Self.copy(buffer) {
            before.append((kept, seconds))
            while before.count > 1, before.reduce(0, { $0 + $1.seconds }) > 1 { before.removeFirst() }
        }
        let begins = resting && talking, ends = !resting && was && !talking
        if begins { resting = false }
        lock.unlock()
        req?.append(buffer)
        if begins { DispatchQueue.main.async { self.soundBegan() } }
        if ends { DispatchQueue.main.async { self.soundEnded() } }
        levelTick += 1
        guard levelTick % 3 == 0, let rms else { return }
        let lvl = min(1, rms * 14)
        DispatchQueue.main.async { self.level = self.isRunning ? self.level * 0.5 + lvl * 0.5 : 0 }   // may land just after stop()
    }

    private static func loudness(_ buffer: AVAudioPCMBuffer) -> Float? {
        let n = Int(buffer.frameLength)
        guard n > 0, let ch = buffer.floatChannelData?[0] else { return nil }
        var sum: Float = 0
        var i = 0
        while i < n { sum += ch[i] * ch[i]; i += 4 }
        return sqrt(sum / Float(max(1, n / 4)))
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let from = buffer.floatChannelData, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let to = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        for c in 0..<Int(buffer.format.channelCount) { to[c].update(from: from[c], count: Int(buffer.frameLength)) }
        return copy
    }

    private func soundBegan() {
        guard mode == .wake, isRunning, !isResting else { return }
        startTask()
    }

    private func soundEnded() {
        guard mode == .wake, isRunning else { return }
        rest()
    }

    /// Waits for his name without speech recognition: only the loudness counts until someone may be talking.
    private func rest() {
        if let rec = recognizer, rec.isAvailable, !rec.supportsOnDeviceRecognition { pauseForPrivacy(); return }
        stopTask()
        generation += 1   // the ended task's last word must not start the next one
        heard = ""
        lock.lock(); before = []; resting = true; lock.unlock()
    }

    private func pauseForPrivacy() {
        problem = "This iPhone can't recognize speech offline, so always-listening is paused to keep your audio private. Use the Talk button or Siri."
        privacyPaused = true
        stop()
    }

    private func startTask() {
        stopTask()
        guard let rec = recognizer, rec.isAvailable else { scheduleRestart(2); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        } else if mode == .wake {
            pauseForPrivacy()
            return
        }
        req.taskHint = .dictation
        req.contextualStrings = Settings.shared.wakeList + [Settings.shared.name]
        lock.lock()
        if mode == .wake { before.forEach { req.append($0.buffer) } }
        (before, request, accepting) = ([], req, true)
        lock.unlock()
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
            guard let self = self, self.mode == .wake, self.isRunning, !self.isResting else { return }
            self.startTask()
        }
    }

    /// What taking one partial transcript did.
    enum TranscriptStep: Equatable { case none, woke, command, ignore }

    /// Takes one partial transcript while waiting for his name or for the command.
    /// Nothing is shown until the wake word is said; after it, only the words of the command are shown.
    @discardableResult
    func takeTranscript(_ text: String) -> TranscriptStep {
        switch mode {
        case .wake:
            guard let m = wakeMatch(text) else { return .none }
            wakeOffset = m.end
            wakeWord = m.word
            mode = .command
            commandText = after(text, m.end)
            heard = commandText
            return .woke
        case .command:
            // A partial transcript can add or remove words before the name. Find the name again in the new text
            // so a stale UTF-16 offset cannot cut off the command. A turn that never began with his name keeps
            // the commandStart rule, applied from the start of the text each time.
            if wakeWord != nil {
                wakeOffset = wakeMatch(text)?.end ?? 0
            } else {
                wakeOffset = commandStart(text, from: 0)
            }
            commandText = after(text, wakeOffset)
            heard = commandText
            return .command
        default:
            return .ignore
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, _ gen: Int) {
        guard gen == generation else { return }
        if let r = result {
            let text = r.bestTranscription.formattedString
            switch mode {
            case .wake:
                if takeTranscript(text) == .woke {
                    onWake?()
                    armSilence(commandText.isEmpty ? 2.5 : 1.4)
                } else if text.count > 220 {
                    startTask()
                    return
                }
            case .command:
                takeTranscript(text)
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

    /// Every spoken form we accept, mapped to the wake word it stands for.
    func variants() -> [String: String] {
        let aliases: [String: [String]] = ["alfred": ["alfredo", "elfred", "alfrid"], "jarvis": ["jervis", "jarvas", "jarves"],
                                           "ultron": ["altron", "ultran", "ultra on", "all tron"]]
        var out: [String: String] = [:]
        for w in Settings.shared.wakeList + [Settings.shared.name.lowercased()] where !w.isEmpty {
            out[w] = w
            for a in aliases[w] ?? [] { out[a] = w }
        }
        return out
    }

    /// Where the first spoken wake word starts and ends (UTF-16 offset) and which wake word it was, if any.
    /// The first one is used so a name said again inside a command ("Alfred, what did Alfred say?") does not cut it.
    private func wakeMatch(_ text: String) -> (start: Int, end: Int, word: String)? {
        let lower = text.lowercased()
        let ns = lower as NSString
        var best: (start: Int, end: Int, word: String)?
        for (spoken, word) in variants().sorted(by: { $0.key < $1.key }) {
            guard let re = try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: spoken) + "\\b"),
                  let m = re.matches(in: lower, range: NSRange(location: 0, length: ns.length)).first else { continue }
            let range = m.range
            let end = range.location + range.length
            if let b = best {
                if range.location < b.start || (range.location == b.start && end > b.end) {
                    best = (range.location, end, word)
                }
            } else {
                best = (range.location, end, word)
            }
        }
        return best
    }

    /// Where the command starts: a name starts it over, unless it only ends what was said ("Yes, Alfred")
    /// or is part of it ("Call Alfred Smith").
    func commandStart(_ text: String, from offset: Int) -> Int {
        guard let m = wakeMatch(text) else { return offset }
        let before = after((text as NSString).substring(to: m.start), offset)
        let named = before.range(of: "\\b(call|ring|phone|text|message|email|facetime|whatsapp|tell|ask|to|for|from|with|about|named|called)$",
                                 options: [.regularExpression, .caseInsensitive]) != nil
        return before.isEmpty || !(named || after(text, m.end).isEmpty) ? m.end : offset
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
    /// `cached` is for a fixed line said often (the tea greeting): a cloud voice's audio is kept in the
    /// Caches folder per (engine, voice, text), so after the first time it starts with no network trip.
    func speak(_ text: String, cached: Bool = false, then done: (() -> Void)? = nil) {
        MainActor.assumeIsolated { Assistant.shared.keepSpeakingAction() }   // a reply cut off here never completes
        stopTask()
        if !isRunning { try? configureSession() }
        stopCloud()
        current = nil   // an earlier line whose end was never reported must not count against this one
        mode = .speaking
        speakDone = done
        watchSpeech(longest(text))
        if let p = CloudProvider(rawValue: Settings.shared.voiceEngine) {
            let file = cached ? Self.cacheFile(p, voice: Settings.shared.cloudVoice(p), text: text) : nil
            if let file, let audio = try? Data(contentsOf: file), !audio.isEmpty, (try? AVAudioPlayer(data: audio)) != nil {
                playCloud(audio, cloudToken, text, p)
            } else {
                if let file { try? FileManager.default.removeItem(at: file) }  // empty or unplayable leftovers
                speakCloud(text, p, saveTo: file)
            }
        } else {
            speakSystem(text)
        }
    }

    /// iOS can lose the sound without a word (the audio system restarts, a voice goes missing). Every later question waits
    /// for the end of this speech, so after `limit`, or when the iPhone voice has been silent for three seconds, it is over.
    private func watchSpeech(_ limit: Double) {
        speechWatch?.cancel()
        let end = Date().addingTimeInterval(limit)
        speechWatch = Task { @MainActor [weak self] in
            var silent = 0
            while let self, self.mode == .speaking {
                try? await Task.sleep(nanoseconds: UInt64(min(1, max(0.05, limit)) * 1_000_000_000))
                guard !Task.isCancelled, self.mode == .speaking else { return }
                silent = self.speaker == nil && self.current != nil && self.current === self.handedOver && !self.synth.isSpeaking ? silent + 1 : 0
                guard silent >= 3 || Date() >= end else { continue }
                self.current = nil
                self.synth.stopSpeaking(at: .immediate)
                self.stopCloud()
                self.afterSpeech()
                return
            }
        }
    }

    private func speakSystem(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.rate = Float(Settings.shared.speechRate)
        u.pitchMultiplier = 0.95
        current = u
        if let speaker { speaker(u); return }
        let say: (AVSpeechSynthesisVoice?) -> Void = { [weak self] voice in
            guard let self, u === self.current, u !== self.handedOver, self.mode == .speaking else { return }
            self.handedOver = u
            u.voice = voice
            self.synth.speak(u)
        }
        withVoice(say)
        // Rather in the iPhone's usual voice than not at all.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { say(nil) }
    }

    /// The voices to try in this order, and the language if none of them is installed. No voice picked: for English the
    /// best British male voice installed, else the en-GB voice of today.
    private var wantedVoice: WantedVoice {
        let s = Settings.shared, english = s.language.hasPrefix("en")
        let ids = [s.voiceEngine == "personal" ? s.personalVoiceID : "", s.voiceID, english ? butlerID ?? "" : ""]
        return WantedVoice(ids: ids.filter { !$0.isEmpty }, language: english ? "en-GB" : s.language)
    }

    /// iOS makes the caller wait while it looks a voice up, seconds at times, so the main thread never asks.
    private func withVoice(_ use: @escaping (AVSpeechSynthesisVoice?) -> Void) {
        let wanted = wantedVoice, find = Self.findVoice
        if let found, found.wanted == wanted { use(found.voice); return }
        Self.lookups.async {
            nonisolated(unsafe) let voice = find(wanted)
            DispatchQueue.main.async { [weak self] in
                if voice != nil { self?.found = (wanted, voice) }
                use(voice)
            }
        }
    }

    /// Where the audio of a fixed line is kept: one file per (engine, voice, text).
    private static func cacheFile(_ p: CloudProvider, voice: String, text: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let v = voice.isEmpty ? p.defaultVoice : voice
        let key = SHA256.hash(data: Data("\(p.rawValue)|\(v)|\(text)".utf8)).map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent("lines", isDirectory: true).appendingPathComponent(key + ".audio")
    }

    @objc private func voicesChanged() {
        DispatchQueue.main.async { self.findButler() }
    }

    private func findButler() {
        Self.loadVoices { [weak self] in
            self?.butlerID = VoiceCatalog.britishButler($0)?.id
            self?.found = nil   // a better or a deleted voice
            self?.withVoice { _ in }   // ready before he first speaks
        }
    }

    /// Fetches the reply's audio from the chosen company, then plays it. Any failure
    /// speaks the same reply with the iPhone voice and adds one line to the log.
    private func speakCloud(_ text: String, _ p: CloudProvider, saveTo file: URL? = nil) {
        cloudToken += 1
        let token = cloudToken
        let key = Keychain.get(p.keyAccount)
        let voice = Settings.shared.cloudVoice(p)
        cloudTask = Task { [weak self] in
            do {
                // Past the deadline the request is cancelled and DeadlineExceeded lands below as .timeout.
                let audio = try await withDeadline(seconds: VoiceEngine.cloudDeadline) {
                    try await CloudVoice.synthesize(p, text: text, voice: voice, key: key, send: Net.send)
                }
                if let file {
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? Protect.write(audio, to: file)
                }
                DispatchQueue.main.async { self?.playCloud(audio, token, text, p) }
            } catch is CancellationError {
                return
            } catch {
                let e: CloudVoiceError
                if error is DeadlineExceeded {
                    e = .timeout
                } else {
                    e = error as? CloudVoiceError ?? .network
                }
                DispatchQueue.main.async { self?.cloudFailed(e, token, text, p) }
            }
        }
    }

    private func playCloud(_ audio: Data, _ token: Int, _ text: String, _ p: CloudProvider) {
        guard token == cloudToken, mode == .speaking else { return }
        cloudTask = nil
        do {
            let pl = try AVAudioPlayer(data: audio)
            pl.delegate = self
            pl.enableRate = true
            pl.rate = Float(min(2, max(0.5, Settings.shared.speechRate / 0.52)))
            player = pl
            cloudReply = (text, p)
            if !pl.play() { throw CloudVoiceError.badAudio }
        } catch {
            player = nil
            cloudReply = nil
            cloudFailed(.badAudio, token, text, p)
        }
    }

    private func cloudFailed(_ e: CloudVoiceError, _ token: Int, _ text: String, _ p: CloudProvider) {
        guard token == cloudToken, mode == .speaking else { return }
        cloudTask = nil
        let line = "\(p.label) voice unavailable (\(e.logDetail)); used the iPhone voice."
        Task { @MainActor in Assistant.shared.addLog("system", line) }
        speakSystem(text)
    }

    /// Stops cloud audio, or a cloud request still on its way. Returns true if there was one.
    @discardableResult
    private func stopCloud() -> Bool {
        let active = cloudTask != nil || player != nil
        cloudToken += 1
        cloudTask?.cancel()
        cloudTask = nil
        player?.stop()
        player = nil
        cloudReply = nil
        return active
    }

    /// Drops a spoken question or the wait for its answer: no completion runs and the mic stays closed.
    func hush() {
        guard mode == .speaking || mode == .command else { return }
        speakDone = nil
        current = nil
        synth.stopSpeaking(at: .immediate)
        stopCloud()
        stopTask()
        mode = .busy
    }

    func stopSpeaking() {
        synth.stopSpeaking(at: .immediate)
        // A stopped AVAudioPlayer sends no delegate call; finish the turn the way a cancelled utterance does.
        // The token keeps a late call from ending a newer utterance started in the meantime.
        guard stopCloud() else { return }
        let token = cloudToken
        DispatchQueue.main.async { [weak self] in
            guard let self, token == self.cloudToken else { return }
            self.afterSpeech()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.utteranceEnded(utterance) }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.utteranceEnded(utterance) }
    }
    /// Only the utterance being spoken now may end the turn; a late callback from an earlier one is ignored.
    func utteranceEnded(_ u: AVSpeechUtterance) {
        guard u === current else { return }
        current = nil
        afterSpeech()
    }
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            guard p === self.player else { return }
            self.player = nil
            self.cloudReply = nil
            self.afterSpeech()
        }
    }
    /// Audio that fails mid-playback: say the reply with the iPhone voice and log it, as cloudFailed does.
    func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async {
            guard p === self.player else { return }
            p.stop()
            self.player = nil
            guard let reply = self.cloudReply else { self.afterSpeech(); return }
            self.cloudReply = nil
            self.cloudFailed(.badAudio, self.cloudToken, reply.text, reply.provider)
        }
    }
    private func afterSpeech() {
        guard mode == .speaking else { return }
        let done = speakDone
        speakDone = nil
        mode = .busy
        if let d = done { d() } else { resume() }
    }

    /// Speech was cut off (call, Siri, media reset, microphone switched off) and no end callback will come:
    /// drop the pending completion, and put the assistant back where it stands after a finished reply.
    private func abandonSpeech() {
        MainActor.assumeIsolated { Assistant.shared.voiceInterrupted() }
        guard mode == .speaking else { return }
        synth.stopSpeaking(at: .immediate)
        current = nil
        speakDone = nil
        mode = .busy
        let conversation = Settings.shared.alwaysListen && isRunning
        MainActor.assumeIsolated { Assistant.shared.phase = conversation ? .listening : .sleeping }
    }

    // MARK: voice lists
    private static func info(_ v: AVSpeechSynthesisVoice) -> VoiceInfo {
        let q: VoiceInfo.Quality = v.quality == .premium ? .premium : v.quality == .enhanced ? .enhanced : .standard
        let g: VoiceInfo.Gender = v.gender == .male ? .male : v.gender == .female ? .female : .unspecified
        return VoiceInfo(id: v.identifier, name: v.name, language: v.language, quality: q,
                         isNovelty: v.voiceTraits.contains(.isNoveltyVoice), isPersonal: v.voiceTraits.contains(.isPersonalVoice), gender: g)
    }

    /// Every installed iPhone voice, Personal Voices included (listed only once allowed). Swapped for a stand-in in tests.
    static var listVoices: () -> [VoiceInfo] = realVoices
    static let realVoices: () -> [VoiceInfo] = { AVSpeechSynthesisVoice.speechVoices().map(info) }

    static func isInstalled(_ id: String) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            lookups.async { done.resume(returning: AVSpeechSynthesisVoice(identifier: id) != nil) }
        }
    }

    /// iOS can need seconds for the list, so it is never asked on the main thread; `done` runs there.
    static func loadVoices(_ done: @escaping ([VoiceInfo]) -> Void) {
        let list = listVoices
        lookups.async {
            let voices = list()
            DispatchQueue.main.async { done(voices) }
        }
    }

    static var personalVoiceStatus: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus {
        AVSpeechSynthesizer.personalVoiceAuthorizationStatus
    }

    static func requestPersonalVoice(_ done: @escaping (AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus) -> Void) {
        AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
            DispatchQueue.main.async { done(status) }
        }
    }

    // MARK: interruptions (calls, Siri, other apps)
    @objc private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        DispatchQueue.main.async {
            if type == .began {
                self.stopTask()
                self.stopCloud()
                MainActor.assumeIsolated { Assistant.shared.cutShort() }
                self.abandonSpeech()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.restartEngine() }
            }
        }
    }
    /// Headphones pulled out or out of reach: he doesn't go on over the loudspeaker.
    @objc private func routeChanged(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { Assistant.shared.cutShort() }
            if self.mode == .speaking { self.stopSpeaking() }   // the pilot's line, or a question about a sheet
            guard self.isRunning else { return }
            // Without "always listen" nothing may hold the microphone on.
            guard Settings.shared.alwaysListen else {
                self.stop()
                MainActor.assumeIsolated { Assistant.shared.voiceSettled() }
                return
            }
            // The microphone went with them; the iPhone's own needs a fresh engine.
            self.restartEngine()
        }
    }
    /// iOS changed the sound hardware (a Bluetooth device came or went, the sample rate changed): it stops the engine.
    /// Without this he stayed silent for good.
    @objc private func engineChanged(_ n: Notification) {
        DispatchQueue.main.async {
            guard (n.object as? AVAudioEngine) === self.engine, self.isRunning else { return }
            self.restartEngine()
        }
    }
    @objc private func mediaReset(_ n: Notification) {
        DispatchQueue.main.async {
            self.restartEngine()
        }
    }
    func restartEngine() {
        let wasOn = isRunning || (Settings.shared.alwaysListen && !privacyPaused)
        cancelRetries()
        abandonSpeech()
        stopCloud()
        stopTask()
        rebuildEngine()
        isRunning = false
        mode = .off
        if wasOn { start() }
        MainActor.assumeIsolated { Assistant.shared.voiceSettled() }
    }
}

/// The Voice section of Settings: engine, voice, speed, language and keys for cloud voices.
struct VoiceSettingsSection: View {
    @ObservedObject private var s = Settings.shared
    @AppStorage("showAllVoiceLanguages") private var allLanguages = false
    @State private var keyDraft = ""
    @State private var note = ""
    @State private var elevenVoices: [CloudVoiceOption] = []
    @State private var loading = false
    @State private var confirmRemoveKey = false
    // Filled in onAppear and on changes, never in body: reading voices and the Keychain is slow.
    @State private var installed: [VoiceInfo] = []
    @State private var sections: [VoiceSection] = []
    @State private var personalList: [VoiceInfo] = []
    @State private var personalStatus: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus = .notDetermined
    @State private var savedKeys: Set<CloudProvider> = []

    private var cloud: CloudProvider? { CloudProvider(rawValue: s.voiceEngine) }

    var body: some View {
        Section {
            Toggle("Always listen for wake words", isOn: $s.alwaysListen)
                .onChange(of: s.alwaysListen) { _, on in
                    if on { Assistant.shared.voice.start() } else { Assistant.shared.voice.stop(); Assistant.shared.voiceSettled() }
                }
            Toggle("Keep listening after he answers", isOn: $s.followUp)
            Toggle("Tea greeting when I only say Alfred", isOn: $s.teaGreeting)
            Toggle("Share my screen when I say Alfred", isOn: $s.shareOnName)
            Picker("Voice engine", selection: $s.voiceEngine) {
                Text("iPhone voice").tag("system")
                Text("Personal Voice").tag("personal")
                ForEach(CloudProvider.allCases) { p in Text(p.label).tag(p.rawValue) }
            }
            .onChange(of: s.voiceEngine) { _, _ in keyDraft = ""; note = "" }
            if s.voiceEngine == "personal" {
                personalRows
            } else if let p = cloud {
                cloudRows(p)
            } else {
                systemRows
            }
            HStack {
                Text("Speed")
                Slider(value: $s.speechRate, in: 0.35...0.65).frame(minHeight: 44).accessibilityLabel("Speaking speed")
            }
            TextField("Speech language (e.g. en-US)", text: $s.language).textInputAutocapitalization(.never)
            Button("Preview voice") { Assistant.shared.previewVoice() }
        } header: {
            Text("Voice")
        } footer: {
            Text(footer)
        }
        Section {
            Toggle("Show Alfred outside the app", isOn: $s.floatButler)
        } footer: {
            Text("When you leave me, a small window with me stays on the screen, and I stand on your Lock Screen. While you share your screen and I guide you, my hand shows where to tap.")
        }
    }

    // MARK: iPhone voices
    @ViewBuilder private var systemRows: some View {
        Picker("Voice", selection: $s.voiceID) {
            Text("Automatic (British butler)").tag("")
            if let v = selectionOutsideList {
                Text("\(v.name) · \(dialectName(v.language))").tag(v.id)
            }
            ForEach(sections) { sec in
                switch sec.kind {
                case .quality(let q):
                    Section(q.title) {
                        ForEach(sec.voices) { v in Text("\(v.name) · \(dialectName(v.language))").tag(v.id) }
                    }
                case .language(let code):
                    Section(languageName(code)) {
                        ForEach(sec.voices) { v in
                            Text(v.quality.label.isEmpty ? v.name : "\(v.name) · \(v.quality.label)").tag(v.id)
                        }
                    }
                }
            }
        }
        .pickerStyle(.navigationLink)
        .onAppear { reloadVoices() }
        .onChange(of: s.language) { _, _ in regroupVoices() }
        .onChange(of: allLanguages) { _, _ in regroupVoices() }
        .onChange(of: s.showNoveltyVoices) { _, _ in regroupVoices() }
        Toggle("Show voices in all languages", isOn: $allLanguages)
        Toggle("Show novelty voices", isOn: $s.showNoveltyVoices)
        if s.voiceID.isEmpty, s.language.hasPrefix("en"), let b = VoiceCatalog.britishButler(installed) {
            Text("Automatic uses \(b.name) · \(dialectName(b.language))").font(.footnote).foregroundStyle(.secondary)
            if b.quality == .standard {
                Text("For a richer butler voice, download an English (UK) male voice: search Settings for Voices.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// The chosen voice when the list doesn't show it (another language), so the picker still names it.
    private var selectionOutsideList: VoiceInfo? {
        guard !s.voiceID.isEmpty, !sections.contains(where: { $0.voices.contains { $0.id == s.voiceID } }) else { return nil }
        return installed.first { $0.id == s.voiceID && !$0.isPersonal }
    }

    private func reloadVoices(then done: @escaping () -> Void = {}) {
        personalStatus = VoiceEngine.personalVoiceStatus
        VoiceEngine.loadVoices { voices in
            installed = voices
            personalList = VoiceCatalog.personal(voices)
            regroupVoices()
            done()
        }
    }

    private func regroupVoices() {
        sections = VoiceCatalog.sections(installed, appLanguage: s.language, showNovelty: s.showNoveltyVoices, allLanguages: allLanguages)
    }

    // MARK: Personal Voice
    @ViewBuilder private var personalRows: some View {
        Group {
            switch personalStatus {
            case .notDetermined:
                Button("Allow Alfred to use my Personal Voice") {
                    VoiceEngine.requestPersonalVoice { status in
                        reloadVoices {
                            personalStatus = status
                            note = status == .authorized && personalList.isEmpty
                                ? "No Personal Voice yet. Make one in Settings › Accessibility › Personal Voice." : ""
                        }
                    }
                }
            case .authorized:
                Picker("Personal Voice", selection: $s.personalVoiceID) {
                    Text("None (use the iPhone voice)").tag("")
                    ForEach(personalList) { v in Text(v.name).tag(v.id) }
                }
            case .denied:
                Text("Not allowed. You can change this in Settings › Accessibility › Personal Voice.")
            case .unsupported:
                Text("This iPhone doesn't support Personal Voice.")
            default:
                EmptyView()
            }
        }
        .onAppear { reloadVoices() }
    }

    // MARK: cloud voices
    @ViewBuilder private func cloudRows(_ p: CloudProvider) -> some View {
        if p.hasOwnKey {
            SecureField(savedKeys.contains(p) ? "Key saved. Paste to replace" : "Paste \(p.label) API key", text: $keyDraft)
                .onAppear(perform: reloadKeys)
            Button("Save key") {
                Keychain.set(p.keyAccount, keyDraft)
                keyDraft = ""
                reloadKeys()
                note = savedKeys.contains(p) ? "Key saved." : "Couldn't save the key."
            }
            .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if savedKeys.contains(p) {
                Button("Remove key", role: .destructive) { confirmRemoveKey = true }
                    .confirmationDialog("Remove the \(p.label) key from this iPhone?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
                        Button("Remove key", role: .destructive) {
                            Keychain.set(p.keyAccount, "")
                            reloadKeys()
                            note = savedKeys.contains(p) ? "Couldn't remove the key." : "Key removed."
                        }
                    }
            }
        }
        if p == .elevenlabs {
            Button(loading ? "Loading voices…" : "Load my ElevenLabs voices") { loadElevenLabsVoices() }
                .disabled(loading)
            Picker("Voice", selection: $s.elevenLabsVoice) {
                Text("Choose a voice").tag("")
                if !s.elevenLabsVoice.isEmpty && !elevenVoices.contains(where: { $0.id == s.elevenLabsVoice }) {
                    Text(s.elevenLabsVoice).tag(s.elevenLabsVoice)
                }
                ForEach(elevenVoices) { v in Text(v.name).tag(v.id) }
            }
            TextField("Or paste a voice ID", text: $s.elevenLabsVoice)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        } else {
            Picker("Voice", selection: voiceBinding(p)) {
                ForEach(p.voices) { v in Text(v.name).tag(v.id) }
            }
        }
    }

    private func voiceBinding(_ p: CloudProvider) -> Binding<String> {
        Binding(get: { s.cloudVoice(p).isEmpty ? p.defaultVoice : s.cloudVoice(p) },
                set: { v in
                    switch p {
                    case .openai: s.openAIVoice = v
                    case .gemini: s.geminiVoice = v
                    case .elevenlabs: s.elevenLabsVoice = v
                    case .bland: s.blandVoice = v
                    }
                })
    }

    private func reloadKeys() {
        savedKeys = Set(CloudProvider.allCases.filter { $0.hasOwnKey && !Keychain.get($0.keyAccount).isEmpty })
    }

    private func loadElevenLabsVoices() {
        loading = true
        Task { @MainActor in
            do {
                elevenVoices = try await CloudVoice.elevenLabsAllVoices(key: Keychain.get(CloudProvider.elevenlabs.keyAccount), send: Net.send)
                note = elevenVoices.isEmpty ? "No voices in this ElevenLabs account." : "\(elevenVoices.count) voices loaded."
            } catch {
                note = "Couldn't load voices (\((error as? CloudVoiceError)?.logDetail ?? "network error"))."
            }
            loading = false
        }
    }

    private func languageName(_ code: String) -> String {
        "\(dialectName(code)) (\(code))"
    }

    /// "en-GB" → "English (United Kingdom)".
    private func dialectName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private var footer: String {
        var lines: [String] = []
        if !note.isEmpty { lines.append(note) }
        if let p = cloud {
            lines.append("\(p.label) voices send Alfred's replies to \(p.label) and cost money on your \(p.label) account. \(p.keyHelp) If it fails, Alfred uses the iPhone voice.")
            if p == .openai {
                lines.append("OpenAI is retiring these speech voices on 6 January 2027; after that Alfred uses the iPhone voice.")
            } else if p == .elevenlabs {
                lines.append("ElevenLabs' default voices expire on 31 December 2026; choose a voice from your own ElevenLabs library.")
            }
        } else if s.voiceEngine == "personal" {
            lines.append("Your Personal Voice stays on this iPhone.")
        } else {
            lines.append("More natural voices: Settings › Accessibility › Spoken Content › Voices. Download an Enhanced or Premium voice, then pick it here.")
        }
        lines.append("Cloud voices (OpenAI, Gemini, ElevenLabs, Bland AI) send Alfred's replies to that company and cost money. The iPhone voice is free and stays on the phone.")
        return lines.joined(separator: "\n\n")
    }
}
