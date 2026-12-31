import AppKit
import Combine

@MainActor final class LookupController: ObservableObject {
    private let engine: Engine
    var acceptsLocalWindow: ((NSWindow) -> Bool)?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var activation: NSObjectProtocol?
    private var timer: Timer?
    private var press: LookupPress?
    private weak var editor: NSTextView?
    private var external = false
    private var hardwarePress = false
    private var request: Task<Void, Never>?
    private var translation: Task<Void, Never>?
    private var dictionary: Task<Void, Never>?
    private var expandWhenReady = false
    private var current: LookupResult?
    private var currentHit: LookupHit?
    private var point = CGPoint.zero
    private let panel = LookupPanel()
    private static let preference = "lookupInOtherApps"

    @Published var autoSentence = UserDefaults.standard.bool(forKey: "lookupAutoSentence") {
        didSet { UserDefaults.standard.set(autoSentence, forKey: "lookupAutoSentence") }
    }
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.preference)
            dismiss()
            refresh()
        }
    }
    @Published private(set) var trusted = false
    @Published private(set) var monitoring = false

    init(engine: Engine) {
        self.engine = engine
        enabled = UserDefaults.standard.bool(forKey: Self.preference)
    }

    func start() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .pressure, .rightMouseDown, .otherMouseDown, .scrollWheel]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event, local: true)
            return event
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.panel.isVisible { self.dismiss() }
                    if self.enabled { self.refresh() }
                }
            }
        refresh()
    }

    func refresh() {
        trusted = AXIsProcessTrusted()
        updateMonitor()
    }

    private func updateMonitor() {
        let listen: Bool
        if #available(macOS 27.3, *) {
            // A target may require an explicit, per-app prompt on the next press.
            listen = enabled
        } else { listen = enabled && trusted }
        let needed = listen || panel.isVisible
        if needed, globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .pressure, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
                self?.handle(event, local: false)
            }
        } else if !needed, let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        monitoring = listen && globalMonitor != nil
    }

    private func handle(_ event: NSEvent, local: Bool) {
        if event.type == .pressure {
            if event.stage == 2 && press != nil && local != external { tick(forceClick: true) }
            return
        }
        if event.type == .leftMouseUp { release(); return }
        if local && panel.owns(event.window) { return }
        if event.type == .scrollWheel {
            if press != nil || panel.isVisible || request != nil { dismiss() }
            return
        }
        dismiss()
        guard event.type == .leftMouseDown, event.clickCount == 1,
              event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        let cursor: CGPoint
        if local {
            guard let window = event.window, acceptsLocalWindow?(window) == true else { return }
            cursor = window.convertPoint(toScreen: event.locationInWindow)
            guard let view = LookupReader.editor(window: window, at: cursor) else { return }
            editor = view
        } else {
            guard monitoring else { return }
            cursor = mouse
        }
        hardwarePress = NSEvent.pressedMouseButtons & 1 == 1
        guard local || hardwarePress else { return }
        external = !local
        press = LookupPress(point: cursor, at: ProcessInfo.processInfo.systemUptime)
        press?.autoSentence = autoSentence
        let clock = Timer(timeInterval: 0.035, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.tick()
            }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func tick(forceClick: Bool = false) {
        // NSTextView can consume mouse-up in a nested tracking loop. For local
        // accessibility presses there may be no physical button state at all.
        if hardwarePress && NSEvent.pressedMouseButtons & 1 == 0 { release(); return }
        if !hardwarePress && NSApp.currentEvent?.type == .leftMouseUp { release(); return }
        guard let anchor = press?.anchor else { release(); return }
        let cursor = hardwarePress ? NSEvent.mouseLocation : anchor
        guard let step = press?.sample(cursor, at: ProcessInfo.processInfo.systemUptime, forceClick: forceClick) else { return }
        switch step {
        case .lookup:
            let moved = press?.moved == true
            let custom = engine.professional ? engine.terms : nil
            point = cursor
            let remote = external
            guard !remote || monitoring, let primary = NSScreen.screens.first else { return }
            let front = remote ? NSWorkspace.shared.frontmostApplication : nil
            if remote {
                guard let front, let id = front.bundleIdentifier,
                      front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                #if compiler(>=6.4.4)
                if #available(macOS 27.3, *) {
                    let options: CFDictionary = [
                        kAXTrustedCheckOptionTargetBundleIdentifier as String: id,
                        kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
                    ] as CFDictionary
                    guard AXIsProcessTrustedWithOptions(options) else { release(); return }
                } else if !AXIsProcessTrusted() { return }
                #else
                guard AXIsProcessTrusted() else { return }
                #endif
            }
            let pid = front?.processIdentifier
            let location = CGPoint(x: cursor.x, y: primary.frame.maxY - cursor.y)
            if let editor {
                if let hit = LookupReader.local(editor, at: cursor, selectionOnly: moved, custom: custom) {
                    display(hit)
                }
                return
            }
            guard let pid else { return }
            let screenHeight = primary.frame.maxY
            request = Task { [weak self] in
                let match = await Task.detached(priority: .userInitiated) {
                    LookupReader.external(at: location, pid: pid, selectionOnly: moved, custom: custom, screenHeight: screenHeight)
                }.value
                guard !Task.isCancelled, let self else { return }
                self.request = nil
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                if let match { self.display(match) }
            }
        case .sentence:
            expandWhenReady = true
            expand()
            release()
        }
    }

    private func display(_ hit: LookupHit) {
        show(expandWhenReady ? (hit.fullSentence ?? hit) : hit)
        if !autoSentence || hit.target.sentence == nil { release() }
    }

    private func expand() {
        if let sentence = currentHit?.fullSentence { show(sentence) }
    }

    private func show(_ hit: LookupHit) {
        let target = hit.target
        currentHit = hit
        translation?.cancel()
        dictionary?.cancel()
        let state = LookupResult(target)
        current = state
        panel.present(state, at: point, marks: hit.marks, expand: { [weak self] in self?.expand() },
                      close: { [weak self] in self?.dismiss() })
        updateMonitor()
        let professional = engine.professional
        if target.word {
            dictionary = Task { [weak state] in
                let value = await Task.detached(priority: .userInitiated) {
                    LookupEntry.read(target, professional: professional)
                }.value
                if !Task.isCancelled { state?.entry = value }
            }
        }
        translation = Task { [weak state, engine] in
            do {
                let result = try await engine.preview(target.text, direction: target.direction, spoken: false)
                guard !Task.isCancelled else { return }
                state?.translation = result.text
            } catch {
                if !Task.isCancelled { state?.error = error.localizedDescription }
            }
        }
    }

    private func release() {
        timer?.invalidate()
        timer = nil
        press = nil
        editor = nil
    }

    func dismiss() {
        release()
        request?.cancel(); request = nil
        translation?.cancel(); translation = nil
        dictionary?.cancel(); dictionary = nil
        current = nil
        currentHit = nil
        expandWhenReady = false
        if panel.isVisible { panel.dismiss(); updateMonitor() }
    }

    func stop() {
        dismiss()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        localMonitor = nil; globalMonitor = nil; activation = nil
    }
}
