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

@MainActor final class Model: ObservableObject {
    let engine: Engine
    let audio: AudioController
    let browser: BrowserBridge
    let diagnostics = LocalDiagnostics()
    @Published var tab = Tab.text {
        didSet { if tab != .settings { previousMode = tab } }
    }
    private var previousMode = Tab.text
    @Published var input = "" {
        didSet { if input != oldValue { resetTranslation() } }
    }
    @Published private(set) var output = ""
    @Published private(set) var direction = Direction.enToZh
    @Published private(set) var provider = ""
    @Published var status = ""
    @Published var busy = false
    private var translating: Task<Void, Never>?
    private let speech = AVSpeechSynthesizer()
    var show: (() -> Void)?
    var showOverlay: (() -> Void)?
    var showQuick: (() -> Void)?
    init(engine: Engine) {
        self.engine = engine
        audio = AudioController(engine: engine)
        browser = BrowserBridge(engine: engine)
    }
    func toggleSettings() { tab = tab == .settings ? previousMode : .settings }
    private func resetTranslation() {
        translating?.cancel()
        busy = false
        status = ""
        provider = ""
        output = ""
        haltSpeech()
    }
    func swapLanguages() {
        let translated = output
        resetTranslation()
        direction = direction == .enToZh ? .zhToEn : .enToZh
        if !translated.isEmpty { input = translated }
    }
    func translate() {
        translating?.cancel()
        let text = input, dir = direction
        busy = true; status = ""; output = ""; provider = ""
        translating = Task { @MainActor in
            do {
                let result = try await engine.translate(text, direction: dir)
                guard !Task.isCancelled else { return }
                output = result.text
                provider = result.provider.replacingOccurrences(of: "（离线模式）", with: "")
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            if !Task.isCancelled { busy = false }
        }
    }
    func cancel() { translating?.cancel(); busy = false; status = "已取消" }
    func openInput() { tab = .text; show?() }
    func capture(_ screenshot: Bool, inPlace: Bool = false) {
        Task { @MainActor in
            do {
                let text = try await (screenshot ? TextCapture.ocr() : TextCapture.selectedText())
                input = text
                translate()
            } catch { status = error.localizedDescription }
            if !inPlace { (showQuick ?? show)?() }
        }
    }
    func paste() {
        guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty else {
            status = "剪贴板里没有文本"
            return
        }
        input = value
    }
    func speak(_ text: String, language: String) {
        guard !audio.running, !audio.preparing, !audio.stopping else { status = "采集时停用播报，避免声学回环。"; return }
        speech.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: language)
        speech.speak(u)
    }
    func haltSpeech() { speech.stopSpeaking(at: .immediate) }
}
