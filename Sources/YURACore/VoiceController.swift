@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

struct VoiceSettings: Codable, Equatable {
    var enabled = false
    var voiceID: String? = nil
    var rate = 1.0

    var boundedRate: Double { rate.isFinite ? min(1.5, max(0.5, rate)) : 1.0 }
}

struct VoiceState: Encodable {
    enum InputStatus: String, Encodable {
        case idle, requesting, recording, finishing, unavailable
    }

    struct Option: Encodable {
        let id: String
        let name: String
        let language: String
    }

    var inputStatus: InputStatus = .idle
    var transcript = ""
    var transcriptRevision = 0
    var notice: String?
    var speaking = false
    var voices: [Option] = []
    var supportsOnDeviceJapanese = false
}

@MainActor
final class VoiceController: NSObject, AVSpeechSynthesizerDelegate {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))
    private let synthesizer = AVSpeechSynthesizer()
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var inputID: UUID?
    private var deadline: Task<Void, Never>?
    private var currentUtterance: ObjectIdentifier?
    private(set) var state = VoiceState()
    var onChange: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
        state.supportsOnDeviceJapanese = recognizer?.supportsOnDeviceRecognition == true
        refreshVoices()
    }

    func refreshVoices() {
        state.voices = Self.installedVoices().map {
            .init(id: $0.identifier, name: $0.name, language: $0.language)
        }
    }

    func startInput() {
        guard inputID == nil else { return }
        state.supportsOnDeviceJapanese = recognizer?.supportsOnDeviceRecognition == true
        guard state.supportsOnDeviceJapanese else {
            state.inputStatus = .unavailable
            state.notice = "このMacで日本語の端末内音声認識を利用できません。"
            onChange?()
            return
        }
        stopSpeaking()
        let id = UUID()
        inputID = id
        state.inputStatus = .requesting
        state.transcript = ""
        state.notice = nil
        onChange?()
        Task { [weak self] in await self?.authorizeAndRecord(id) }
    }

    func stopInput() {
        guard let id = inputID else { return }
        guard state.inputStatus == .recording else {
            if state.inputStatus == .requesting { cancelInput() }
            return
        }
        releaseMicrophone()
        request?.endAudio()
        state.inputStatus = .finishing
        onChange?()
        setDeadline(id, seconds: 3)
    }

    func cancelInput() {
        guard inputID != nil else { return }
        endSession()
        state.inputStatus = .idle
        state.transcript = ""
        state.notice = nil
        onChange?()
    }

    private func authorizeAndRecord(_ id: UUID) async {
        let speechPermission = await Self.speechAllowed()
        guard inputID == id else { return }
        guard speechPermission else {
            complete(id, error: "システム設定でYURAの音声認識を許可してください。")
            return
        }
        let microphoneAllowed = await Self.microphoneAllowed()
        guard inputID == id else { return }
        guard microphoneAllowed else {
            complete(id, error: "システム設定でYURAのマイク使用を許可してください。")
            return
        }
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            complete(id, error: "日本語の端末内音声認識が現在利用できません。")
            return
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            complete(id, error: "使用できるマイクが見つかりません。")
            return
        }
        let bufferRequest = SFSpeechAudioBufferRecognitionRequest()
        bufferRequest.requiresOnDeviceRecognition = true
        bufferRequest.shouldReportPartialResults = true
        bufferRequest.taskHint = .dictation
        request = bufferRequest
        audioEngine = engine

        recognition = recognizer.recognitionTask(with: bufferRequest) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in self?.receive(id, text: text, final: final, failed: failed) }
        }

        // The tap appends audio directly to the local recognizer. There is no file or network writer.
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            bufferRequest.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            complete(id, error: "マイクを開始できませんでした。接続先を確認してください。")
            return
        }
        state.inputStatus = .recording
        setDeadline(id, seconds: 45)
        onChange?()
    }

    private func receive(_ id: UUID, text: String?, final: Bool, failed: Bool) {
        guard inputID == id else { return }
        if let text { state.transcript = text }
        if final || failed {
            complete(id, error: failed ? "音声認識が途中で終了しました。" : nil)
        } else {
            onChange?()
        }
    }

    private func complete(_ id: UUID, error: String?) {
        guard inputID == id else { return }
        let text = state.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        endSession()
        state.transcript = text
        if !text.isEmpty {
            state.transcriptRevision += 1
            state.inputStatus = .idle
            state.notice = error
        } else if let error {
            state.inputStatus = .unavailable
            state.notice = error
        } else {
            state.inputStatus = .idle
            state.notice = "音声を認識できませんでした。"
        }
        onChange?()
    }

    private func releaseMicrophone() {
        guard let audioEngine else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        self.audioEngine = nil
    }

    private func endSession() {
        inputID = nil
        deadline?.cancel()
        deadline = nil
        releaseMicrophone()
        request?.endAudio()
        request = nil
        recognition?.cancel()
        recognition = nil
    }

    private func setDeadline(_ id: UUID, seconds: Int) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.inputID == id else { return }
            if self.state.inputStatus == .recording { self.stopInput() }
            else { self.complete(id, error: "音声認識の確定が間に合いませんでした。") }
        }
    }

    private static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: true
        case .notDetermined:
            await withCheckedContinuation { result in
                SFSpeechRecognizer.requestAuthorization { result.resume(returning: $0 == .authorized) }
            }
        default: false
        }
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    /// An explicit playback action may play with automatic reading disabled.
    func speak(_ text: String, settings: VoiceSettings) {
        guard inputID == nil else { return }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        let available = Self.installedVoices()
        guard let voice = available.first(where: { $0.identifier == settings.voiceID }) ??
                available.first(where: { $0.language.hasPrefix("ja") }) else {
            state.notice = "日本語の読み上げ音声をこのMacで利用できません。"
            onChange?()
            return
        }
        stopSpeaking()
        let utterance = AVSpeechUtterance(string: content)
        utterance.voice = voice
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate,
                                                                   AVSpeechUtteranceDefaultSpeechRate * Float(settings.boundedRate)))
        currentUtterance = ObjectIdentifier(utterance)
        state.speaking = true
        state.notice = nil
        synthesizer.speak(utterance)
        onChange?()
    }

    func stopSpeaking() {
        guard currentUtterance != nil else { return }
        currentUtterance = nil
        state.speaking = false
        synthesizer.stopSpeaking(at: .immediate)
        onChange?()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        didEndUtterance(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        didEndUtterance(ObjectIdentifier(utterance))
    }

    private nonisolated func didEndUtterance(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance == id else { return }
            self.currentUtterance = nil
            self.state.speaking = false
            self.onChange?()
        }
    }

    private static func installedVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter {
                // Restrict playback to macOS voices. Exclude extensions and personal voices.
                let id = $0.identifier
                return id.hasPrefix("com.apple.voice.") ||
                    id.hasPrefix("com.apple.speech.synthesis.voice.") || id.hasPrefix("com.apple.ttsbundle.")
            }
            .sorted {
                let lhsJapanese = $0.language.hasPrefix("ja"), rhsJapanese = $1.language.hasPrefix("ja")
                if lhsJapanese != rhsJapanese { return lhsJapanese }
                if $0.language != $1.language { return $0.language < $1.language }
                if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                return $0.identifier < $1.identifier
            }
    }
}
