import AppKit
import SwiftUI
import AVFoundation
import Combine

enum Tab: String, CaseIterable, Identifiable {
    case text = "文本翻译"
    case audio = "实时字幕"
    case browser = "网页翻译"
    case settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .text: "character.bubble"
        case .audio: "waveform"
        case .browser: "globe"
        case .settings: "gearshape"
        }
    }
}

@MainActor final class Model: ObservableObject {
    let engine: Engine
    let audio: AudioController
    let browser: BrowserBridge
    let diagnostics = LocalDiagnostics()
    @Published var tab = Tab.text
    @Published var input = ""
    @Published var output = ""
    @Published var direction = Direction.enToZh
    @Published var status = ""
    @Published var busy = false
    private var translating: Task<Void, Never>?
    private let speech = AVSpeechSynthesizer()
    var show: (() -> Void)?
    var showOverlay: (() -> Void)?
    var showQuick: (() -> Void)?
    init() {
        let engine = Engine(); self.engine = engine
        audio = AudioController(engine: engine)
        browser = BrowserBridge(engine: engine)
    }
    func translate() {
        translating?.cancel()
        let text = input, dir = direction
        busy = true; status = "翻译中…"; output = ""
        translating = Task { @MainActor in
            do {
                let result = try await engine.translate(text, direction: dir)
                guard !Task.isCancelled else { return }
                output = result.text; status = result.provider
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            if !Task.isCancelled { busy = false }
        }
    }
    func cancel() { translating?.cancel(); busy = false; status = "已取消" }
    func openInput() { tab = .text; show?() }
    func capture(_ screenshot: Bool) {
        Task { @MainActor in
            do {
                let text = try await (screenshot ? TextCapture.ocr() : TextCapture.selectedText())
                input = text; tab = .text; (showQuick ?? show)?(); translate()
            } catch { tab = .text; (showQuick ?? show)?(); status = error.localizedDescription }
        }
    }
    func paste() {
        if let value = NSPasteboard.general.string(forType: .string) { input = value }
    }
    func speak(_ text: String, language: String) {
        guard !audio.running, !audio.preparing, !audio.stopping else { status = "采集时停用播报，避免声学回环。"; return }
        speech.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: language)
        speech.speak(u)
    }
    func haltSpeech() { speech.stopSpeaking(at: .immediate) }
    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
}
