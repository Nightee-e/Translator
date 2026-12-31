import SwiftUI
import AppKit

@MainActor final class LookupResult: ObservableObject {
    let target: LookupTarget
    @Published var translation = ""
    @Published var error = ""
    @Published var entry: LookupEntry?
    @Published var height = CGFloat(98)
    @Published var expanded = false
    @Published var copied = false
    init(_ target: LookupTarget) { self.target = target }
}

private struct LookupCard: View {
    @ObservedObject var result: LookupResult
    let expand: () -> Void
    let close: () -> Void
    let resize: (CGFloat) -> Void
    private var target: LookupTarget { result.target }
    private let bodyFont = Font.custom("Palatino", size: 14.5)

    private func heading(_ label: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 20, weight: .regular)).foregroundStyle(.primary.opacity(0.74))
                .fixedSize()
            Rectangle().fill(.primary.opacity(0.11)).frame(height: 1)
        }
    }

    private func action(_ name: String, symbol: String, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: perform) {
                HStack {
                    Text(name).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4).frame(height: 33).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.primary.opacity(0.75))
        }
    }

    @ViewBuilder private var translation: some View {
        if !result.translation.isEmpty {
            Text(result.translation).font(target.word ? bodyFont.bold() : .system(size: 16, weight: .medium))
                .lineSpacing(3)
        } else if !result.error.isEmpty {
            Text(result.error).foregroundStyle(.secondary)
        } else { Text("正在离线翻译…").foregroundStyle(.secondary) }
    }

    @ViewBuilder private var word: some View {
        let record = result.entry
        let detail = record?.definition ?? ""
        let grammar = ["noun", "verb", "adjective", "adverb", "pronoun", "preposition", "conjunction", "exclamation"]
            .first { detail.hasPrefix($0 + " ") } ?? ""
        let gloss = String(detail.dropFirst(grammar.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let main = result.translation
        let matching = !main.isEmpty && gloss.hasPrefix(main)
        let tail = matching ? String(gloss.dropFirst(main.count)) : gloss
        heading(target.direction == .enToZh ? "简体中文 - 英语" : "英语 - 简体中文")
        VStack(alignment: .leading, spacing: 5) {
            let headword = Text(target.text).font(.custom("Palatino-Bold", size: 17))
            let pronunciation = record?.pronunciation?.replacingOccurrences(of: ", AmE ", with: ",\nAmE ")
            let sounds = Text(pronunciation.map { "  " + $0 } ?? "").font(.system(size: 16)).foregroundColor(.secondary)
            let form = Text(grammar.isEmpty ? "" : "   " + grammar).font(.system(size: 14.5, weight: .medium)).foregroundColor(.secondary)
            Text("\(headword)\(sounds)\(form)").lineSpacing(2)
            VStack(alignment: .leading, spacing: 4) {
                if matching && tail.count < 45 {
                    Text("\(Text(main).bold())\(Text(tail).foregroundColor(.secondary))").font(bodyFont)
                } else {
                    translation
                    if !tail.isEmpty {
                        Text(tail).font(bodyFont).lineSpacing(4)
                            .lineLimit(result.expanded ? nil : 7)
                        if tail.count > 165 && !result.expanded {
                            Button("更多") { result.expanded = true }.buttonStyle(.link)
                        }
                    }
                }
            }.padding(.leading, 15)
        }.padding(.leading, 13)
        if let example = record?.example {
            heading("例句").padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(example.source).font(bodyFont)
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
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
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
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { result.height = ceil($0) }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(result.height, 304))
            if target.word {
                action("在「词典」中打开", symbol: "book.closed") {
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
        .padding(.horizontal, 25).padding(.top, 15).padding(.bottom, 11)
        .frame(width: LookupPanel.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize(ceil($0)) }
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
            let backdrop = r.insetBy(dx: -2, dy: -1).integral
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
            NSColor.yellow.withAlphaComponent(canRender ? 1 : 0.48).setFill()
            NSBezierPath(rect: backdrop).fill()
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

/// A nonactivating panel hosts a popover material without making another
/// application's window resign key. All measurements are in screen points.
@MainActor final class LookupPanel: NSPanel {
    static let width = CGFloat(390)
    private static let tip = CGFloat(11)
    private let material = NSVisualEffectView()
    private let tint = NSImageView()
    private let marker = LookupHighlightView()
    private let highlight = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
    private var point = CGPoint.zero
    private var screenFrame = CGRect.zero
    private var above = false
    private weak var active: LookupResult?
    private var host: NSView?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "长按查词"
        for panel in [self, highlight] {
            panel.isOpaque = false
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isFloatingPanel = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel.animationBehavior = .none
            panel.isExcludedFromWindowsMenu = true
        }
        highlight.ignoresMouseEvents = true
        highlight.backgroundColor = .clear
        highlight.contentView = marker
        highlight.hasShadow = false
        backgroundColor = .clear
        hasShadow = true
        material.material = .popover
        material.state = .active
        material.blendingMode = .behindWindow
        contentView = material
        material.addSubview(tint)
    }

    static func placement(at point: CGPoint, frame: CGRect, height: CGFloat, above: Bool) -> CGRect {
        let x = min(max(frame.minX, point.x - width / 2), frame.maxX - width)
        let y = above ? point.y + 1 : point.y - height - 1
        return CGRect(x: round(x), y: round(max(frame.minY, min(y, frame.maxY - height))), width: width, height: height)
    }

    func present(_ result: LookupResult, at cursor: CGPoint, marks: [LookupMark], expand: @escaping () -> Void, close: @escaping () -> Void) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main else { return }
        screenFrame = screen.visibleFrame.insetBy(dx: 4, dy: 4)
        above = cursor.y - screenFrame.minY < 430 && screenFrame.maxY - cursor.y > cursor.y - screenFrame.minY
        let visible = marks.filter { LookupGeometry.valid($0.rect) && $0.rect.intersects(screen.frame) }
        var anchor = CGRect(x: cursor.x, y: cursor.y - 14, width: 0, height: 28)
        if !visible.isEmpty {
            anchor = visible.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -2, dy: -1).integral.intersection(screen.frame)
            highlight.setFrame(anchor, display: false)
            marker.update(visible, origin: anchor.origin)
            highlight.orderFrontRegardless()
            highlight.displayIfNeeded()
        } else {
            marker.update([], origin: .zero)
            highlight.orderOut(nil)
        }
        let x = visible.count == 1 ? anchor.midX : cursor.x
        point = CGPoint(x: x, y: above ? anchor.maxY + 1 : anchor.minY - 1)
        active = result
        let view = NSHostingView(rootView: LookupCard(result: result, expand: expand, close: close) { [weak self, weak result] h in
            guard let self, let result, self.active === result else { return }
            self.resize(h)
        })
        view.sizingOptions = []
        host?.removeFromSuperview()
        host = view
        material.addSubview(view)
        resize(196)
        if !isVisible {
            let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            alphaValue = fade ? 0 : 1
            orderFrontRegardless()
            if fade {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    animator().alphaValue = 1
                }
            }
        }
    }

    private func resize(_ height: CGFloat) {
        let tip = Self.tip
        let rect = Self.placement(at: point, frame: screenFrame, height: height + tip, above: above)
        if frame != rect { setFrame(rect, display: true) }
        let body = CGRect(x: 0, y: above ? tip : 0, width: Self.width, height: height)
        host?.frame = body
        let x = min(Self.width - 34, max(34, point.x - rect.minX))
        let y = above ? body.minY : body.maxY
        let sign: CGFloat = above ? -1 : 1
        let path = NSBezierPath(roundedRect: body, xRadius: 20, yRadius: 20)
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: x - 16, y: y - sign))
        arrow.curve(to: NSPoint(x: x - 3, y: y + sign * 9),
                   controlPoint1: NSPoint(x: x - 11, y: y), controlPoint2: NSPoint(x: x - 8, y: y + sign * 5))
        arrow.curve(to: NSPoint(x: x + 3, y: y + sign * 9),
                   controlPoint1: NSPoint(x: x - 1, y: y + sign * 11.5), controlPoint2: NSPoint(x: x + 1, y: y + sign * 11.5))
        arrow.curve(to: NSPoint(x: x + 16, y: y - sign),
                   controlPoint1: NSPoint(x: x + 8, y: y + sign * 5), controlPoint2: NSPoint(x: x + 11, y: y))
        arrow.close()
        material.maskImage = NSImage(size: rect.size, flipped: false) { _ in
            NSColor.black.setFill()
            path.fill(); arrow.fill()
            return true
        }
        tint.frame = material.bounds
        tint.image = NSImage(size: rect.size, flipped: false) { _ in
            NSColor.textBackgroundColor.withAlphaComponent(0.54).setFill()
            path.fill(); arrow.fill()
            return true
        }
        invalidateShadow()
    }

    func dismiss() {
        active = nil
        highlight.orderOut(nil)
        marker.update([], origin: .zero)
        orderOut(nil)
        host?.removeFromSuperview()
        host = nil
    }
}
