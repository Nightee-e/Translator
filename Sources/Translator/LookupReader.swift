import AppKit
import ApplicationServices

enum LookupReader {
    static let limit = 4096

    /// Read only the editor being pressed, never the field that happens to have focus.
    @MainActor static func editor(window: NSWindow, at point: CGPoint) -> NSTextView? {
        guard let root = window.contentView,
              let view = root.hitTest(window.convertPoint(fromScreen: point)) as? NSTextView,
              view.isEditable, view.delegate as? NSSecureTextField == nil,
              !view.isFieldEditor else { return nil }
        return view
    }

    @MainActor static func local(_ view: NSTextView, at point: CGPoint, selectionOnly: Bool, custom: String?) -> LookupHit? {
        guard let window = view.window else { return nil }
        let location = view.convert(window.convertPoint(fromScreen: point), from: nil)
        guard view.visibleRect.contains(location) else { return nil }
        let text = view.string as NSString
        let selection = view.selectedRange()
        let index = view.characterIndexForInsertion(at: location)
        guard index <= text.length else { return nil }
        let visible = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        func fragments(_ r: NSRange) -> [LookupMark] {
            var parts: [LookupMark] = []
            var i = r.location
            while i < NSMaxRange(r) && parts.count < 24 {
                var actual = NSRange(location: NSNotFound, length: 0)
                let remaining = NSRange(location: i, length: NSMaxRange(r) - i)
                let box = view.firstRect(forCharacterRange: remaining, actualRange: &actual)
                guard actual.location != NSNotFound, actual.length > 0, NSMaxRange(actual) > i,
                      NSMaxRange(actual) <= text.length else { break }
                let font = view.textStorage?.attribute(.font, at: i, effectiveRange: nil) as? NSFont ?? view.font
                if LookupGeometry.valid(box), visible.intersects(box) {
                    parts.append(LookupMark(rect: box.intersection(visible), text: text.substring(with: actual),
                                            font: font?.fontName, size: font?.pointSize))
                }
                i = NSMaxRange(actual)
            }
            return parts
        }
        func result(_ sample: LookupSample, base: Int) -> LookupHit? {
            guard let target = LookupTarget.resolve(sample, custom: custom) else { return nil }
            func map(_ r: NSRange) -> [LookupMark] {
                fragments(NSRange(location: base + r.location, length: r.length))
            }
            let marks = map(target.range)
            let tolerance: CGFloat = selectionOnly ? 6 : 1
            guard marks.contains(where: { $0.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }) else { return nil }
            return LookupHit(target: target, marks: marks, sentenceMarks: target.sentenceRange.map(map) ?? [])
        }
        if selection.length > 0, selection.location <= index, index <= NSMaxRange(selection),
           NSMaxRange(selection) <= text.length, selection.length <= limit,
           let selected = result(.selection(text.substring(with: selection)), base: selection.location) {
            return selected
        }
        guard !selectionOnly else { return nil }
        for i in [index, index - 1] where i >= 0 && i < text.length {
            let glyph = text.rangeOfComposedCharacterSequence(at: i)
            let rect = view.firstRect(forCharacterRange: glyph, actualRange: nil)
            guard rect.contains(point) else { continue }
            let range = contextRange(i, length: text.length)
            return result(.position(text.substring(with: range), i - range.location), base: range.location)
        }
        return nil
    }

    private static func contextRange(_ index: Int, length: Int) -> NSRange {
        let lower = max(0, index - 768)
        return NSRange(location: lower, length: min(length, index + 769) - lower)
    }

    private static func attribute(_ node: AXUIElement, _ name: String, _ arg: CFTypeRef? = nil) -> CFTypeRef? {
        var result: CFTypeRef?
        let status: AXError
        if let arg {
            status = AXUIElementCopyParameterizedAttributeValue(node, name as CFString, arg, &result)
        } else {
            status = AXUIElementCopyAttributeValue(node, name as CFString, &result)
        }
        return status == .success ? result : nil
    }

    private static func range(_ value: CFTypeRef?) -> NSRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &r),
              r.location >= 0, r.length >= 0, r.location < Int.max - r.length else { return nil }
        return NSRange(location: r.location, length: r.length)
    }

    private static func parent(_ node: AXUIElement) -> AXUIElement? {
        guard let p = attribute(node, kAXParentAttribute), CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(p, to: AXUIElement.self)
    }

    private static func string(_ node: AXUIElement, _ r: NSRange) -> String? {
        var raw = CFRange(location: r.location, length: r.length)
        guard r.length > 0, r.length <= limit, let param = AXValueCreate(.cfRange, &raw),
              let text = attribute(node, kAXStringForRangeParameterizedAttribute, param) as? String,
              text.utf16.count == r.length else { return nil }
        return text
    }

    private static func box(_ value: CFTypeRef?) -> CGRect? {
        var r = CGRect.zero
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &r), LookupGeometry.valid(r) else { return nil }
        return r
    }

    private static func bounds(_ node: AXUIElement, _ r: NSRange) -> CGRect? {
        var raw = CFRange(location: r.location, length: r.length)
        guard let arg = AXValueCreate(.cfRange, &raw) else { return nil }
        return box(attribute(node, kAXBoundsForRangeParameterizedAttribute, arg))
    }

    private static func frame(_ node: AXUIElement) -> CGRect? {
        var location = CGPoint.zero, size = CGSize.zero
        guard let origin = attribute(node, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              AXValueGetValue(origin as! AXValue, .cgPoint, &location),
              let dimension = attribute(node, kAXSizeAttribute), CFGetTypeID(dimension) == AXValueGetTypeID(),
              AXValueGetValue(dimension as! AXValue, .cgSize, &size) else { return nil }
        let result = CGRect(origin: location, size: size)
        return LookupGeometry.valid(result) ? result : nil
    }

    /// A real selection needs both text and hit-tested geometry. An element's
    /// value alone is never evidence that its entire contents were selected.
    private static func selection(_ node: AXUIElement, _ p: CGPoint, dragging: Bool) -> LookupHit? {
        guard let r = range(attribute(node, kAXSelectedTextRangeAttribute)),
              r.length > 0, r.length <= limit, let selection = attribute(node, kAXSelectedTextAttribute) as? String,
              selection.utf16.count == r.length,
              let target = LookupTarget.resolve(.selection(selection)) else { return nil }
        return LookupGeometry.make(target, text: selection as NSString, p: p, dragging: dragging) {
            bounds(node, NSRange(location: r.location + $0.location, length: $0.length))
        }
    }

    // Rich web content often exposes text marker geometry on the web area
    // rather than character offsets on individual static text leaves.
    private static func webRects(_ web: AXUIElement, range: CFTypeRef, length: Int) -> ((NSRange) -> CGRect?)? {
        guard CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() else { return nil }
        let first = AXTextMarkerRangeCopyStartMarker(range as! AXTextMarkerRange)
        let last = AXTextMarkerRangeCopyEndMarker(range as! AXTextMarkerRange)
        guard let start = attribute(web, "AXIndexForTextMarker", first) as? Int,
              start >= 0, start < Int.max - limit,
              let end = attribute(web, "AXIndexForTextMarker", last) as? Int,
              end == start + length else { return nil }
        return { r in
            guard let a = attribute(web, "AXTextMarkerForIndex", NSNumber(value: start + r.location)),
                  let b = attribute(web, "AXTextMarkerForIndex", NSNumber(value: start + NSMaxRange(r))),
                  CFGetTypeID(a) == AXTextMarkerGetTypeID(), CFGetTypeID(b) == AXTextMarkerGetTypeID() else { return nil }
            let pair = AXTextMarkerRangeCreate(kCFAllocatorDefault, a as! AXTextMarker, b as! AXTextMarker)
            return box(attribute(web, "AXBoundsForTextMarkerRange", pair))
        }
    }

    private static func webSelection(_ web: AXUIElement, point: CGPoint, dragging: Bool) -> LookupHit? {
        guard let selection = attribute(web, "AXSelectedTextMarkerRange"),
              let area = box(attribute(web, "AXBoundsForTextMarkerRange", selection)),
              area.insetBy(dx: -6, dy: -6).contains(point),
              let text = attribute(web, "AXStringForTextMarkerRange", selection) as? String,
              let target = LookupTarget.resolve(.selection(text)) else { return nil }
        if let provider = webRects(web, range: selection, length: text.utf16.count) {
            return LookupGeometry.make(target, text: text as NSString, p: point, dragging: dragging, rect: provider)
        }
        // A provider can expose the bounds of a selection but no index API.
        // Accept only an untrimmed, single-line selection in this case.
        guard area.height <= 36, !text.contains("\n"), target.text == text,
              area.width <= CGFloat(text.utf16.count) * area.height * 2.2,
              area.contains(point) else { return nil }
        return LookupHit(target: target, marks: [LookupMark(rect: area, text: text)])
    }

    /// Resolve one bounded label. Geometry is mandatory even when the label
    /// contains a single short paragraph. Shared by AX and the replay tests.
    static func resolveLabel(_ value: String, point: CGPoint, hint: Int?, selected: String?, dragging: Bool,
                             custom: String?, rect: (NSRange) -> CGRect?) -> LookupHit? {
        let text = value as NSString
        guard text.length > 0, text.length <= limit else { return nil }
        if let selected, !selected.isEmpty, selected.utf16.count <= text.length,
           dragging || selected != value {
            var start = 0
            for _ in 0..<32 where start < text.length {
                let r = text.range(of: selected, options: .literal, range: NSRange(location: start, length: text.length - start))
                guard r.location != NSNotFound else { break }
                if let target = LookupTarget.resolve(.selection(selected)),
                   let match = LookupGeometry.make(target, text: selected as NSString, p: point, dragging: dragging, rect: {
                       rect(NSRange(location: r.location + $0.location, length: $0.length))
                   }) { return match }
                start = NSMaxRange(r)
            }
        }
        guard !dragging, let i = LookupGeometry.index(at: point, text: text, hint: hint, rect: rect),
              let target = LookupTarget.resolve(.position(value, i), custom: custom) else { return nil }
        return LookupGeometry.make(target, text: text, p: point, dragging: false, rect: rect)
    }

    private static func staticHit(_ node: AXUIElement, web: AXUIElement?, point: CGPoint, hint: Int?,
                                  selected: String?, dragging: Bool, custom: String?) -> LookupHit? {
        guard let value = attribute(node, kAXValueAttribute) as? String, !value.isEmpty,
              value.utf16.count <= limit else { return nil }
        func resolve(_ provider: (NSRange) -> CGRect?) -> LookupHit? {
            resolveLabel(value, point: point, hint: hint, selected: selected, dragging: dragging, custom: custom, rect: provider)
        }
        if let result = resolve({ bounds(node, $0) }) { return result }
        if let web, let span = attribute(web, "AXTextMarkerRangeForUIElement", node),
           let original = attribute(web, "AXStringForTextMarkerRange", span) as? String,
           original.utf16.elementsEqual(value.utf16),
           let markers = webRects(web, range: span, length: value.utf16.count),
           let result = resolve(markers) { return result }
        guard let frame = frame(node), frame.insetBy(dx: -2, dy: -2).contains(point) else { return nil }
        var one = CFRange(location: 0, length: 1)
        let arg = AXValueCreate(.cfRange, &one)
        let rich = arg.flatMap { attribute(node, kAXAttributedStringForRangeParameterizedAttribute, $0) as? NSAttributedString }
        let traits = rich.flatMap { $0.length > 0 ? $0.attribute(NSAttributedString.Key("AXFont"), at: 0, effectiveRange: nil) as? [String: Any] : nil }
        let size = (traits?["AXFontSize"] as? NSNumber)?.doubleValue
        let font: NSFont
        if let size, size > 0, size < 180 {
            font = (traits?["AXFontName"] as? String).flatMap { NSFont(name: $0, size: size) } ?? NSFont.systemFont(ofSize: size)
        } else {
            // Without font information only reconstruct a single, tightly
            // bounded line. Never guess a wrap position from a paragraph box.
            guard frame.height <= 36, !value.contains("\n") else { return nil }
            let estimate = NSFont.systemFont(ofSize: 16)
            let width = (value as NSString).size(withAttributes: [.font: estimate]).width
            guard width > 0 else { return nil }
            font = NSFont.systemFont(ofSize: 16 * frame.width / width)
        }
        guard let layout = LookupTextLayout(text: value, frame: frame, font: font) else { return nil }
        return resolve(layout.rect)
    }

    static func external(at p: CGPoint, pid: pid_t, selectionOnly: Bool, custom: String?, screenHeight: CGFloat) -> LookupHit? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success,
              let hit else { return nil }
        var cursor: AXUIElement? = hit
        var candidates: [(AXUIElement, String)] = []
        for _ in 0..<12 {
            guard let node = cursor else { break }
            AXUIElementSetMessagingTimeout(node, 0.12)
            guard let role = attribute(node, kAXRoleAttribute) as? String,
                  attribute(node, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                  attribute(node, "AXProtectedContent") as? Bool != true else { return nil }
            if [kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole, "AXWebArea"].contains(role) {
                candidates.append((node, role))
            }
            if role == kAXWindowRole || role == "AXWebArea" { break }
            cursor = parent(node)
        }

        func screen(_ hit: LookupHit) -> LookupHit {
            func convert(_ m: LookupMark) -> LookupMark {
                var mark = m
                mark.rect.origin.y = screenHeight - m.rect.maxY
                return mark
            }
            return LookupHit(target: hit.target, marks: hit.marks.map(convert), sentenceMarks: hit.sentenceMarks.map(convert))
        }

        var position = p
        guard let argument = AXValueCreate(.cgPoint, &position) else { return nil }
        let web = candidates.first(where: { $0.1 == "AXWebArea" })?.0
        if let web, let match = webSelection(web, point: p, dragging: selectionOnly) { return screen(match) }
        var selected: String?
        for (node, _) in candidates {
            if let explicit = selection(node, p, dragging: selectionOnly) { return screen(explicit) }
            if let text = attribute(node, kAXSelectedTextAttribute) as? String,
               !text.isEmpty, text.utf16.count <= limit { selected = text }
        }
        for (node, role) in candidates {
            let index = range(attribute(node, kAXRangeForPositionParameterizedAttribute, argument))?.location
            if role == kAXStaticTextRole,
               let match = staticHit(node, web: web, point: p, hint: index, selected: selected,
                                     dragging: selectionOnly, custom: custom) { return screen(match) }
            guard let index, let n = attribute(node, kAXNumberOfCharactersAttribute) as? Int,
                  n > 0, index <= n, n <= Int32.max else { continue }
            let context = contextRange(index, length: n)
            guard let value = string(node, context) else { continue }
            if let match = resolveLabel(value, point: p, hint: index - context.location, selected: selected,
                                        dragging: selectionOnly, custom: custom, rect: { r in
                bounds(node, NSRange(location: context.location + r.location, length: r.length))
            }) { return screen(match) }
        }
        return nil
    }
}
