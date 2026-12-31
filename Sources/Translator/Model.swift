import AppKit
import SwiftUI
import AVFoundation
import Combine

enum Tab: String {
    case text = "文本翻译"
    case audio = "实时字幕"
    case browser = "网页翻译"
    case settings = "设置"
    static let modes: [Tab] = [.text, .audio, .browser]
}

@MainActor protocol DictationInput: AnyObject {
    func start(useVoiceProcessing: Bool, onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
               onError: @escaping (String) -> Void) async throws
    func stop()
}
extension MicCapture: DictationInput {}

@MainActor private final class DictationSession {
    let lane = SpeechLane()
    let microphone: any DictationInput
    var gate = FinalSegmentGate()
    var task: Task<Void, Never>?
    var timeout: Task<Void, Never>?
    init(microphone: any DictationInput) { self.microphone = microphone }
}

enum DictationState { case idle, preparing, listening, finishing }

@MainActor final class Model: ObservableObject {
    let engine: Engine
    let audio: AudioController
    let browser: BrowserBridge
    let diagnostics = LocalDiagnostics()
    @Published var tab = Tab.text {
        didSet {
            if tab != oldValue { cancelDictation() }
            if tab != .settings { previousMode = tab }
        }
    }
    private var previousMode = Tab.text
    @Published var input = "" {
        didSet {
            if input != oldValue {
                previewInput(input, extending: !oldValue.isEmpty && input.hasPrefix(oldValue))
            }
        }
    }
    @Published private(set) var output = ""
    @Published private(set) var updating = false
    @Published private(set) var dictationState = DictationState.idle
    @Published private(set) var speechDraft: String?
    var dictating: Bool { dictationState != .idle }
    var displayedInput: String { speechDraft ?? input }
    private let preview = LiveTranslation()
    private var dictation: DictationSession?
    @Published private(set) var direction = Direction.enToZh
    @Published private(set) var provider = ""
    @Published var status = ""
    @Published var busy = false
    private var translating: Task<Void, Never>?
    private let speech = AVSpeechSynthesizer()
    var show: (() -> Void)?
    var showOverlay: (() -> Void)?
    var showQuick: (() -> Void)?
    init(engine: Engine, captionPreferences: TranslationPreferences? = nil) {
        self.engine = engine
        audio = AudioController(engine: engine, preferences: captionPreferences)
        browser = BrowserBridge(engine: engine)
    }
    func toggleSettings() { tab = tab == .settings ? previousMode : .settings }
    private func previewInput(_ text: String, extending: Bool) {
        translating?.cancel()
        busy = false
        haltSpeech()
        status = ""
        if !extending { output = ""; provider = "" }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            resetTranslation()
            return
        }
        updating = true
        let dir = direction
        preview.submit(text, direction: dir, spoken: dictating, engine: engine) { [weak self] result in
            guard let self, self.direction == dir, self.displayedInput.hasPrefix(text) else { return }
            self.updating = self.displayedInput != text
            switch result {
            case .success(let value):
                self.output = value.text
                self.provider = value.provider + " · 预览"
            case .failure(let error):
                self.output = ""
                self.provider = ""
                self.status = error.localizedDescription
            }
        }
    }

    private func resetTranslation() {
        preview.cancel()
        updating = false
        translating?.cancel()
        busy = false
        status = ""
        provider = ""
        output = ""
        haltSpeech()
    }
    func swapLanguages() {
        cancelDictation()
        let translated = updating ? "" : output
        resetTranslation()
        direction = direction == .enToZh ? .zhToEn : .enToZh
        if !translated.isEmpty && translated != input { input = translated }
        else if !input.isEmpty { previewInput(input, extending: false) }
    }
    func translate() {
        guard !dictating else { return }
        preview.cancel()
        updating = false
        translating?.cancel()
        let text = input, dir = direction
        busy = true; status = ""; output = ""; provider = ""
        translating = Task { @MainActor in
            do {
                let result = try await engine.translate(text, direction: dir)
                guard !Task.isCancelled else { return }
                output = result.text
                provider = result.displayProvider
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            if !Task.isCancelled { busy = false }
        }
    }
    func cancel() { resetTranslation(); status = "已取消" }
    func openInput() { tab = .text; show?() }
    func capture(_ screenshot: Bool, inPlace: Bool = false) {
        guard !dictating else { return }
        Task { @MainActor in
            do {
                let text = try await (screenshot ? TextCapture.ocr() : TextCapture.selectedText())
                guard !dictating else { return }
                input = text
                translate()
            } catch { status = error.localizedDescription }
            if !inPlace { (showQuick ?? show)?() }
        }
    }
    func paste() {
        guard !dictating else { return }
        guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty else {
            status = "剪贴板里没有文本"
            return
        }
        input = value
    }
    func speak(_ text: String, language: String) {
        guard !dictating, !audio.running, !audio.preparing, !audio.stopping else { status = "采集时停用播报，避免声学回环。"; return }
        speech.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: language)
        speech.speak(u)
    }
    func haltSpeech() { speech.stopSpeaking(at: .immediate) }
}

extension Model {
    func startDictation(using source: (any DictationInput)? = nil, allowDownload: Bool = true) {
        guard !dictating, !busy else { return }
        guard !audio.preparing, !audio.running, !audio.stopping else {
            status = "请先停止实时字幕，再使用语音输入。"
            return
        }
        haltSpeech()
        status = ""
        let session = DictationSession(microphone: source ?? MicCapture())
        let dir = direction
        dictation = session
        dictationState = .preparing
        session.task = Task { @MainActor [weak self, weak session] in
            guard let self, let session, self.dictation === session, !Task.isCancelled else { return }
            do {
                let feed = try await session.lane.prepare(direction: dir, hints: self.engine.speechHints(for: dir),
                    allowDownload: allowDownload, onResult: { [weak self, weak session] value, final, end in
                        guard let self, let session, self.dictation === session else { return }
                        self.receiveDictation(value, final: final, end: end, session: session)
                    }, onError: { [weak self, weak session] error in
                        guard let self, let session, self.dictation === session else { return }
                        self.cancelDictation(message: error)
                    })
                try Task.checkCancellation()
                try await session.microphone.start(useVoiceProcessing: false, onBuffer: { feed.send($0) },
                    onError: { [weak self, weak session] error in
                        Task { @MainActor in
                            guard let self, let session, self.dictation === session else { return }
                            self.cancelDictation(message: error)
                        }
                    })
                try Task.checkCancellation()
                guard self.dictation === session else { return }
                self.dictationState = .listening
            } catch {
                if self.dictation === session { self.cancelDictation(message: error.localizedDescription) }
            }
        }
    }

    private func receiveDictation(_ text: String, final: Bool, end: Double, session: DictationSession) {
        guard session.gate.isNew(end: end) else { return }
        let snippet = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let space = direction == .enToZh && input.last?.isWhitespace == false ? " " : ""
        let combined = input + space + snippet
        if final {
            guard session.gate.accept(text: snippet, final: true, end: end) else { return }
            speechDraft = nil
            input = combined
        } else if !snippet.isEmpty, combined != speechDraft {
            let previous = displayedInput
            speechDraft = combined
            previewInput(combined, extending: combined.hasPrefix(previous))
        }
    }

    func finishDictation() {
        guard let session = dictation else { return }
        if dictationState == .preparing { cancelDictation(); return }
        guard dictationState == .listening else { return }
        session.microphone.stop()
        dictationState = .finishing
        session.timeout = Task { @MainActor [weak self, weak session] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, let session, self.dictation === session else { return }
            self.cancelDictation(message: "语音定稿超时，已保留确认的文字。")
        }
        session.task = Task { @MainActor [weak self, weak session] in
            guard let self, let session, self.dictation === session, !Task.isCancelled else { return }
            do {
                try await session.lane.finishUtterance()
                if self.dictation === session { self.cancelDictation() }
            } catch {
                if self.dictation === session { self.cancelDictation(message: error.localizedDescription) }
            }
        }
    }

    func cancelDictation(message: String = "") {
        guard let session = dictation else { return }
        dictation = nil
        session.task?.cancel()
        session.timeout?.cancel()
        if dictationState != .finishing { session.microphone.stop() }
        dictationState = .idle
        Task { await session.lane.stop() }
        if speechDraft != nil {
            speechDraft = nil
            previewInput(input, extending: false)
        }
        if !message.isEmpty { status = message }
    }
}
