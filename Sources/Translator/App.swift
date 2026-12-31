import AppKit
import SwiftUI
import Combine

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var window: NSWindow!
    private var overlay: NSPanel?
    private var quick: NSPanel?
    private var hotkeys: Hotkeys?
    private var model: Model!
    private var lookup: LookupController!
    private var tabObservation: AnyCancellable?
    private let modesID = NSToolbarItem.Identifier("Translator.modes")
    private let settingsID = NSToolbarItem.Identifier("Translator.settings")
    private lazy var modes = NSToolbarItemGroup(itemIdentifier: modesID,
        titles: Tab.modes.map(\.rawValue), selectionMode: .selectOne, labels: nil,
        target: self, action: #selector(selectMode))
    private lazy var preferences = NSToolbarItem(itemIdentifier: settingsID)
    func applicationDidFinishLaunching(_ notification: Notification) {
        model = Model(engine: Engine(), captionPreferences: UserDefaults.standard)
        lookup = LookupController(engine: model.engine)
        model.show = { [weak self] in self?.showWindow() }
        model.showOverlay = { [weak self] in self?.showCaptions() }
        model.showQuick = { [weak self] in self?.showQuickPanel() }
        let size = NSSize(width: 820, height: 474)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Translator"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        let toolbar = NSToolbar(identifier: "Translator")
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [modesID]
        toolbar.delegate = self
        window.toolbar = toolbar
        tabObservation = model.$tab.sink { [weak self] tab in
            guard let self else { return }
            if let index = Tab.modes.firstIndex(of: tab) {
                window.title = "Translator"
                window.titleVisibility = .hidden
                if !toolbar.items.contains(where: { $0.itemIdentifier == self.modesID }) {
                    toolbar.insertItem(withItemIdentifier: modesID, at: 1)
                }
                modes.selectedIndex = index
            } else if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == self.modesID }) {
                toolbar.removeItem(at: index)
                window.title = "设置"
                window.titleVisibility = .visible
            }
            let action = tab == .settings ? "完成设置" : "设置"
            preferences.image = NSImage(systemSymbolName: tab == .settings ? "checkmark" : "gearshape",
                                        accessibilityDescription: action)
            preferences.label = action
            preferences.toolTip = action
        }
        window.delegate = self
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: RootView(model: model, lookup: lookup))
        host.sizingOptions = []
        window.contentViewController = host
        lookup.acceptsLocalWindow = { [weak self] candidate in
            guard let self else { return false }
            return candidate === self.quick || (candidate === self.window && self.model.tab == .text)
        }
        lookup.start()
        window.contentMinSize = NSSize(width: 520, height: 412)
        window.setContentSize(size)
        window.center()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = BrandMark.menuBarImage()
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "文本翻译", action: #selector(text), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "快速翻译  ⌘⇧T", action: #selector(showQuickPanel), keyEquivalent: ""))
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
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, modesID, .flexibleSpace, settingsID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == modesID {
            modes.label = "翻译模式"
            modes.controlRepresentation = .expanded
            return modes
        }
        if id == settingsID {
            preferences.target = self
            preferences.action = #selector(toggleSettings)
            return preferences
        }
        return nil
    }
    @objc private func selectMode() {
        guard Tab.modes.indices.contains(modes.selectedIndex) else { return }
        model.tab = Tab.modes[modes.selectedIndex]
    }
    @objc private func toggleSettings() { model.toggleSettings() }
    private func showWindow() {
        if quick?.isVisible == true { model.cancelDictation() }
        quick?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func showQuickPanel() {
        let panel: NSPanel
        if let quick { panel = quick }
        else {
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 360), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            panel.delegate = self
            panel.title = "快速翻译"; panel.isReleasedWhenClosed = false; panel.level = .floating
            let host = NSHostingController(rootView: TranslationView(model: model, engine: model.engine, quick: true))
            host.sizingOptions = []
            panel.contentViewController = host
            panel.contentMinSize = NSSize(width: 360, height: 310)
            panel.setContentSize(NSSize(width: 430, height: 360))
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
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 248), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "实时双语字幕"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        let host = NSHostingController(rootView: OverlayView(audio: model.audio))
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: 600, height: 248))
        panel.contentMinSize = NSSize(width: 320, height: 100)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 300, y: frame.minY + 60))
        }
        overlay = panel
        panel.orderFrontRegardless()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    func windowWillClose(_ notification: Notification) { model.cancelDictation() }
    func windowWillMiniaturize(_ notification: Notification) { model.cancelDictation() }
    func applicationDidHide(_ notification: Notification) { model.cancelDictation(); lookup.dismiss() }
    func applicationDidBecomeActive(_ notification: Notification) { lookup?.refresh() }
    func applicationWillTerminate(_ notification: Notification) {
        lookup.stop()
        model.cancelDictation()
        hotkeys?.close()
        model.browser.stop()
    }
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
