import SwiftUI
import AppKit

@MainActor final class LookupResult: ObservableObject {
    let target: LookupTarget
    @Published var translation = ""
    @Published var error = ""
    @Published var entry: LookupEntry?
    @Published var expanded = false
    @Published var copied = false
    init(_ target: LookupTarget) { self.target = target }
}

private struct LookupCard: View {
    @ObservedObject var result: LookupResult
    let expand: () -> Void
    let close: () -> Void
    private var target: LookupTarget { result.target }
    private let bodyFont = Font.custom("Palatino", size: 14.5)
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { scheme == .dark ? .white : .black }
    private let chinese = "STSongti-SC-Bold"

    private func heading(_ label: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 20, weight: .regular)).foregroundStyle(.primary)
                .fixedSize()
            Rectangle().fill(.primary.opacity(0.11)).frame(height: 1)
        }
    }

    private func action(_ name: String, symbol: String, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(.primary.opacity(0.12)).frame(height: 0.5)
            Button(action: perform) {
                HStack {
                    Text(name).font(.system(size: 13, weight: .bold))
                    Spacer()
                    Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4).frame(height: 33.5).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.primary)
        }
    }

    @ViewBuilder private var translation: some View {
        if !result.translation.isEmpty {
            Text(result.translation).font(target.word ? bodyFont.bold() : .system(size: 16, weight: .medium)).foregroundStyle(ink)
                .lineSpacing(3)
        } else if !result.error.isEmpty {
            Text(result.error).foregroundStyle(.secondary)
        } else { Text("正在离线翻译…").foregroundStyle(.secondary) }
    }

    private func wordHeading(_ record: LookupEntry?) -> Text {
        let cjk = target.direction == .zhToEn
        let headword = Text(target.text).font(.custom(cjk ? chinese : "Palatino-Bold", size: cjk ? 17 : 18)).foregroundColor(ink)
        let pronunciation = record?.pronunciation?.replacingOccurrences(of: ", AmE ", with: ",\nAmE ")
        let sounds = Text(pronunciation.map { "  " + $0 } ?? "")
            .font(.system(size: 17)).foregroundColor(.secondary)
        let form = Text(record?.grammar.map { "   " + $0 } ?? "")
            .font(.system(size: 14.5, weight: .medium)).foregroundColor(.secondary)
        return Text("\(headword)\(sounds)\(form)")
    }

    @ViewBuilder private func meanings(_ record: LookupEntry?, detail: String) -> some View {
        let main = result.translation.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = detail.range(of: main, options: [.caseInsensitive, .anchored]).flatMap { range in
            !main.isEmpty && (range.upperBound == detail.endIndex || detail[range.upperBound].isWhitespace) ? range : nil
        }
        let tail = prefix.map { detail[$0.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines) } ?? detail
        if let prefix, !tail.contains("\n") && tail.count < 45 {
            let term = Text(String(detail[prefix])).foregroundColor(ink)
                .font(.custom(target.direction == .enToZh ? chinese : "Palatino-Bold", size: 14.5))
            let note = Text(tail.isEmpty ? "" : "  " + tail).foregroundColor(.secondary).font(.system(size: 14.5))
            Text("\(term)\(note)")
        } else {
            if !main.isEmpty || detail.isEmpty { translation }
            if !tail.isEmpty {
                Text(tail).font(bodyFont).lineSpacing(4).foregroundStyle(ink)
                    .lineLimit(result.expanded ? nil : 7)
                if (tail.count > 100 || tail.filter({ $0 == "\n" }).count >= 7) && !result.expanded {
                    Button("更多") { result.expanded = true }.buttonStyle(.link)
                }
            }
        }
        if let usages = record?.usages {
            ForEach(usages.indices, id: \.self) { index in
                let pair = usages[index]
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 5))
                        .baselineOffset(3).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(pair.source).font(.custom(chinese, size: 14.5)).foregroundStyle(.secondary)
                        Text(pair.target).font(bodyFont).foregroundStyle(ink)
                    }
                }.padding(.top, 1)
            }
        }
    }

    @ViewBuilder private var word: some View {
        let record = result.entry
        let detail = record?.definition ?? ""
        heading("简体中文 - 英语")
        VStack(alignment: .leading, spacing: target.direction == .zhToEn ? 3 : 5) {
            wordHeading(record).lineSpacing(2)
            VStack(alignment: .leading, spacing: 4) {
                meanings(record, detail: detail)
            }.padding(.leading, 15)
        }.padding(.leading, 13).padding(.top, target.direction == .zhToEn ? -2 : 0)
        if let example = record?.example {
            heading("例句").padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(example.source).font(bodyFont).foregroundStyle(ink)
                Text(example.target).font(.system(size: 14)).foregroundStyle(.secondary)
            }.padding(.leading, 13)
        }
        if let related = record?.related, !related.isEmpty {
            if record?.example != nil && !result.expanded {
                Button("更多相关术语") { result.expanded = true }
                    .font(.system(size: 12, weight: .semibold)).buttonStyle(.link).padding(.leading, 13)
            } else {
                heading("相关术语").padding(.top, 3)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(related, id: \.source) { pair in
                        Text("\(Text(pair.source).bold())   \(Text(pair.target).foregroundColor(.secondary))").font(bodyFont)
                    }
                }.padding(.leading, 13)
            }
        } else if record != nil && detail.isEmpty && record?.example == nil {
            Text("本机词典暂无详细释义。").foregroundStyle(.secondary).padding(.leading, 13)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if target.word { word }
                    else {
                        heading(target.direction == .enToZh ? "英语" : "简体中文")
                        Text(target.text).font(target.direction == .enToZh ? bodyFont : .system(size: 15))
                            .lineSpacing(3).padding(.leading, 13)
                        heading(target.direction == .enToZh ? "简体中文" : "英语").padding(.top, 3)
                        translation.padding(.leading, 13)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 11)
                if target.word {
                    action("在「词典」中打开", symbol: "character.book.closed") {
                        guard let term = target.text.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                              let url = URL(string: "dict://" + term) else { return }
                        close()
                        NSWorkspace.shared.open(url)
                    }
                }
                if target.sentence != nil {
                    action("翻译整句", symbol: "translate", perform: expand)
                        .help("查看所在句子的完整翻译")
                }
                if !target.word || target.sentence == nil {
                    action(result.copied ? "已复制" : "复制译文", symbol: result.copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        result.copied = NSPasteboard.general.setString(result.translation, forType: .string)
                    }.disabled(result.translation.isEmpty)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(.horizontal, 25).padding(.top, 16).padding(.bottom, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A temporary, click-through highlight. Do not alter another application's
/// selected range, its clipboard, or its attributed text.
@MainActor final class LookupHighlightView: NSView {
    private var marks: [LookupMark] = []
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ pieces: [LookupMark], origin: CGPoint) {
        marks = pieces.map { piece in
            var mark = piece
            mark.rect = piece.rect.offsetBy(dx: -origin.x, dy: -origin.y)
            return mark
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for mark in marks {
            let r = mark.rect
            let backdrop = r.insetBy(dx: -3, dy: -2).integral
            let text = mark.text.trimmingCharacters(in: .newlines)
            let size = mark.size ?? min(r.height * 0.79, 128)
            let font = mark.font.flatMap { NSFont(name: $0, size: size) } ?? NSFont.systemFont(ofSize: size)
            let caption = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            let natural = caption.size()
            let scale = r.width / max(natural.width, 1)
            let canRender = !text.isEmpty && !text.contains("\n") && natural.height <= r.height * 1.3 &&
                (0.74...1.28).contains(scale)
            // Paint dark type over solid yellow when the glyph metrics agree.
            // Keep the underlying text legible for custom fonts and complex layouts.
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 4
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.set()
            NSColor.yellow.withAlphaComponent(canRender ? 1 : 0.48).setFill()
            NSBezierPath(rect: backdrop).fill()
            NSGraphicsContext.restoreGraphicsState()
            if canRender {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: backdrop).addClip()
                let transform = NSAffineTransform()
                transform.translateX(by: r.minX, yBy: (r.midY - natural.height / 2).rounded())
                transform.scaleX(by: scale, yBy: min(1, r.height / natural.height))
                transform.concat()
                caption.draw(at: .zero)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }
}

/// The only custom window is a click-through anchor for the yellow text.
/// AppKit draws the complete popover, including its arrow, material and shadow.
@MainActor final class LookupPanel: NSObject, NSPopoverDelegate {
    static let preferredSize = CGSize(width: 390, height: 406)
    private let popover = NSPopover()
    private let marker = LookupHighlightView()
    private let anchor = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
    private var closeAction: (() -> Void)?
    var isVisible: Bool { popover.isShown || anchor.isVisible }

    override init() {
        super.init()
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.hasShadow = false
        anchor.isReleasedWhenClosed = false
        anchor.hidesOnDeactivate = false
        anchor.ignoresMouseEvents = true
        anchor.isFloatingPanel = true
        anchor.level = .popUpMenu
        anchor.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        anchor.animationBehavior = .none
        anchor.isExcludedFromWindowsMenu = true
        anchor.contentView = marker
        popover.behavior = .applicationDefined
        popover.delegate = self
    }

    func owns(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window === anchor || window === popover.contentViewController?.view.window
    }

    // Ask AppKit to keep its arrow centered on the text, leaving horizontal
    // edge avoidance to the system. Allow for the arrow and screen margins.
    static func layout(for box: CGRect, in frame: CGRect) -> (size: CGSize, edge: NSRectEdge) {
        let below = box.minY - frame.minY
        let above = frame.maxY - box.maxY
        let flip = below < preferredSize.height + 20 && above > below
        let available = max(above, below) - 20
        return (CGSize(width: min(preferredSize.width, max(1, frame.width - 12)),
                       height: min(preferredSize.height, max(120, available))),
                flip ? .maxY : .minY)
    }

    func present(_ result: LookupResult, at cursor: CGPoint, marks: [LookupMark],
                 expand: @escaping () -> Void, close: @escaping () -> Void) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main else { return }
        let visible = marks.filter { LookupGeometry.valid($0.rect) && $0.rect.intersects(screen.frame) }
        let fallback = CGRect(x: cursor.x - 1, y: cursor.y - 12, width: 2, height: 24)
        let union = visible.reduce(CGRect.null) { $0.union($1.rect) }
        let region = (visible.isEmpty ? fallback : union.intersection(screen.frame)).insetBy(dx: -3, dy: -2).integral
        let frame = region.insetBy(dx: -6, dy: -6)
        let layout = Self.layout(for: region, in: screen.visibleFrame)
        // The system leaves a small gap between the tip and the anchor.
        // Anchor to the glyph rect so the tip meets the yellow padding.
        var target = region.insetBy(dx: 0, dy: 2).offsetBy(dx: -frame.minX, dy: -frame.minY)
        if visible.count > 1 {
            target.origin.x = min(target.maxX - 2, max(target.minX, cursor.x - frame.minX - 1))
            target.size.width = 2
        }

        anchor.setFrame(frame, display: false)
        marker.update(visible, origin: frame.origin)
        anchor.orderFrontRegardless()
        anchor.displayIfNeeded()
        closeAction = close
        let view = NSHostingController(rootView: LookupCard(result: result, expand: expand, close: close))
        view.sizingOptions = []
        view.view.frame = CGRect(origin: .zero, size: layout.size)
        popover.animates = !popover.isShown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = view
        popover.contentSize = layout.size
        popover.show(relativeTo: target, of: marker, preferredEdge: layout.edge)
    }

    func popoverDidClose(_ notification: Notification) {
        let action = closeAction
        clear()
        action?()
    }

    private func clear() {
        closeAction = nil
        anchor.orderOut(nil)
        marker.update([], origin: .zero)
        popover.contentViewController = nil
    }

    func dismiss() {
        closeAction = nil
        popover.animates = false
        if popover.isShown { popover.close() }
        clear()
    }
}
