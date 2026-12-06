import AVFoundation
import Foundation
import Speech

enum SpeechFailure: Error, Equatable, LocalizedError {
    case notAuthorized
    case recognizerUnavailable
    /// Server-based recognition is never used (confidentiality): without an on-device model JARVIS
    /// does not listen and the user can type the command instead.
    case onDeviceUnsupported
    case audio(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized: "Microphone or speech recognition access is off. Enable both for JARVIS in Settings, or type your command."
        case .recognizerUnavailable: "Speech recognition is not available right now. You can type your command."
        case .onDeviceUnsupported: "On-device speech recognition is not available for your language on this iPhone. JARVIS never sends audio off the device, so please type your command or download the language under Settings > General > Keyboard > Dictation."
        case .audio(let detail): "The microphone could not start: \(detail)"
        }
    }
}

/// Push-to-talk, on-device speech recognition. One `start` → partial results → one final result.
@MainActor
final class SpeechRecognizer {
    private let recognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var latest = ""
    private var finished = true
    private var onResult: (@MainActor (String, Bool) -> Void)?

    /// Seconds of silence after the last recognized words before the command is considered complete.
    var silenceTimeout = 1.6

    init(locale: Locale = .current) {
        recognizer = SFSpeechRecognizer(locale: locale)
    }

    var isListening: Bool { !finished }

    static func requestAuthorization() async -> Bool {
        let speech: Bool = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// `onResult(text, isFinal)` is called on the main actor for every partial and once for the final text.
    func start(onResult: @escaping @MainActor (String, Bool) -> Void) throws {
        stop(deliverFinal: false)
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVAudioApplication.shared.recordPermission == .granted else { throw SpeechFailure.notAuthorized }
        guard let recognizer, recognizer.isAvailable else { throw SpeechFailure.recognizerUnavailable }
        guard recognizer.supportsOnDeviceRecognition else { throw SpeechFailure.onDeviceUnsupported }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        self.request = request
        self.onResult = onResult
        latest = ""

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
            try session.setActive(true, options: [])
            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            Self.installTap(on: input, format: format, request: request)
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            stop(deliverFinal: false)
            throw SpeechFailure.audio(error.localizedDescription)
        }
        finished = false

        task = Self.makeTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, failed in
            Task { @MainActor [weak self] in
                guard let self, !self.finished else { return }
                if let text, !text.isEmpty {
                    self.latest = text
                    self.onResult?(text, false)
                    self.armSilenceTimer()
                }
                if isFinal || failed { self.stop(deliverFinal: true) }
            }
        }
    }

    // These closures are called on audio / recognition queues, so they are created in `nonisolated`
    // context: a closure formed inside a main-actor method would otherwise be main-actor isolated.
    private nonisolated static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func makeTask(recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest,
                                             handler: @escaping @Sendable (String?, Bool, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
        }
    }

    /// Ends listening; delivers whatever was recognized as the final result (once).
    func stop(deliverFinal: Bool = true) {
        silenceTimer?.cancel()
        silenceTimer = nil
        let wasListening = !finished
        finished = true
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        if wasListening { try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation]) }
        let callback = onResult
        onResult = nil
        if deliverFinal, wasListening { callback?(latest, true) }
    }

    private func armSilenceTimer() {
        silenceTimer?.cancel()
        let seconds = silenceTimeout
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stop(deliverFinal: true)
        }
    }
}
