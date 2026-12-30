import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var window: NSWindow!
    private var overlay: NSPanel?
    private var quick: NSPanel?
    private var hotkeys: Hotkeys?
    private var model: Model!
    func applicationDidFinishLaunching(_ notification: Notification) {
        model = Model()
        model.show = { [weak self] in self?.showWindow() }
        model.showOverlay = { [weak self] in self?.showCaptions() }
        model.showQuick = { [weak self] in self?.showQuickPanel() }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Translator"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: RootView(model: model))
        window.minSize = NSSize(width: 760, height: 510); window.center()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: "Translator")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "输入翻译  ⌘⇧T", action: #selector(text), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "截图 OCR  ⌘⇧O", action: #selector(ocr), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "实时字幕", action: #selector(audio), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "显示悬浮字幕", action: #selector(showCaptions), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "网页翻译", action: #selector(browser), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "设置", action: #selector(settings), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Translator", action: #selector(quit), keyEquivalent: ""))
        for item in menu.items { item.target = self }
        statusItem.menu = menu
        hotkeys = Hotkeys { [weak self] id in
            guard let self else { return }
            switch id { case 1: self.showQuickPanel(); case 2: self.model.capture(false); case 3: self.ocr(); default: break }
        }
        if let failed = hotkeys?.failed, !failed.isEmpty { model.status = "部分全局快捷键被占用（\(failed)）" }
        showWindow()
    }
    private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    private func showQuickPanel() {
        let panel: NSPanel
        if let quick { panel = quick }
        else {
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 365), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            panel.title = "快速翻译"; panel.isReleasedWhenClosed = false; panel.level = .floating
            panel.contentViewController = NSHostingController(rootView: QuickView(model: model))
            panel.minSize = NSSize(width: 400, height: 300)
            panel.hidesOnDeactivate = false
            quick = panel
        }
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let frame = screen.visibleFrame, size = panel.frame.size
            let x = max(frame.minX, min(mouse.x - size.width/2, frame.maxX-size.width))
            let y = max(frame.minY, min(mouse.y - size.height, frame.maxY-size.height))
            panel.setFrameOrigin(NSPoint(x:x,y:y))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
    @objc private func text() { model.openInput() }
    @objc private func ocr() { model.capture(true) }
    @objc private func audio() { model.tab = .audio; showWindow() }
    @objc private func browser() { model.tab = .browser; showWindow() }
    @objc private func settings() { model.tab = .settings; showWindow() }
    @objc func showCaptions() {
        if let overlay { overlay.orderFrontRegardless(); return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 185), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "实时双语字幕"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.contentViewController = NSHostingController(rootView: OverlayView(audio: model.audio))
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 300, y: frame.minY + 60))
        }
        overlay = panel
        panel.orderFrontRegardless()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { hotkeys?.close(); model.browser.stop() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main struct TranslatorApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        _ = delegate
    }
}
