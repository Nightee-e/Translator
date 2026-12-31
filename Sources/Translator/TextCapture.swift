import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Vision
#if canImport(SelectedTextKit)
import SelectedTextKit
#endif

@MainActor enum TextCapture {
    static func selectedText() async throws -> String {
        guard AXIsProcessTrusted() else {
            throw CoreError.message("请在系统设置 → 隐私与安全性 → 辅助功能授权 Translator。")
        }
        let system = AXUIElementCreateSystemWide()
        var focus: CFTypeRef?
        if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focus) == .success,
           let focus, CFGetTypeID(focus) == AXUIElementGetTypeID() {
            let element = unsafeBitCast(focus, to: AXUIElement.self)
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &role)
            if role as? String == "AXSecureTextField" { throw CoreError.message("安全输入框不读取。") }
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
               let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        #if canImport(SelectedTextKit)
        if let text = try await SelectedTextManager.shared.getSelectedText(strategies: [.accessibility, .menuAction, .shortcut]),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        #endif
        // Opt-in global shortcut only. Restore the full pasteboard snapshot only when
        // no other process has changed it since the new copy was observed.
        let board = NSPasteboard.general
        let before = board.changeCount
        var snapshot: [[(NSPasteboard.PasteboardType, Data)]] = []
        var size = 0
        for item in board.pasteboardItems ?? [] {
            var entry: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { throw CoreError.message("剪贴板含无法安全恢复的内容；请手动复制。") }
                size += data.count
                guard size <= 8 * 1024 * 1024 else { throw CoreError.message("剪贴板内容较大；请手动复制。") }
                entry.append((type, data))
            }
            snapshot.append(entry)
        }
        guard board.changeCount == before else { throw CoreError.message("剪贴板已变化，请重试。") }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
        else { throw CoreError.message("无法模拟复制，请手动复制后使用输入翻译。") }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(35))
            if board.changeCount != before {
                let copiedCount = board.changeCount
                let result = board.string(forType: .string)
                if board.changeCount == copiedCount {
                    let items = snapshot.map { entry -> NSPasteboardItem in
                        let item = NSPasteboardItem()
                        for (type, data) in entry { item.setData(data, forType: type) }
                        return item
                    }
                    board.clearContents()
                    if !items.isEmpty { board.writeObjects(items) }
                }
                if let result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return result }
                break
            }
        }
        throw CoreError.message("没有读取到选中文字；可手动复制或截图 OCR。")
    }
    static func requestAccessibility() {
        if #available(macOS 27.3, *),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
           NSWorkspace.shared.open(url) { return }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
    static func ocr() async throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("translator-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-i", "-x", file.path]
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            proc.terminationHandler = { _ in c.resume() }
            do { try proc.run() } catch { c.resume(throwing: error) }
        }
        guard FileManager.default.fileExists(atPath: file.path) else { throw CoreError.message("截图取消或未授权屏幕录制。") }
        return try await recognizeImage(at: file)
    }
    // Same production OCR path, usable without screen capture for fixture tests.
    nonisolated static func recognizeImage(at file: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // English-first can drop Chinese lines or turn Han characters into Latin noise.
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            try VNImageRequestHandler(url: file).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            guard !text.isEmpty else { throw CoreError.message("没有识别到文字。") }
            return text
        }.value
    }
}

// Carbon hotkeys are registered without a global keystroke monitor.
@MainActor final class Hotkeys {
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private let action: (UInt32) -> Void
    private(set) var failed: [UInt32] = []
    init(action: @escaping (UInt32) -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, ptr in
            guard let event, let ptr else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let s = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard s == noErr else { return s }
            let instance = Unmanaged<Hotkeys>.fromOpaque(ptr).takeUnretainedValue()
            let key = id.id
            DispatchQueue.main.async { instance.action(key) }
            return noErr
        }, 1, &type, ptr, &handler)
        guard status == noErr else { failed = [1,2,3]; return }
        for (id, key) in [(UInt32(1), kVK_ANSI_T), (UInt32(2), kVK_ANSI_D), (UInt32(3), kVK_ANSI_O)] {
            var ref: EventHotKeyRef?
            let s = RegisterEventHotKey(UInt32(key), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x54524E53, id: id), GetApplicationEventTarget(), 0, &ref)
            if s == noErr, let ref { refs.append(ref) } else { failed.append(id) }
        }
    }
    func close() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}
