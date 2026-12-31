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

    @MainActor static func local(_ view: NSTextView, at point: CGPoint, selectionOnly: Bool) -> LookupSample? {
        guard let window = view.window else { return nil }
        let location = view.convert(window.convertPoint(fromScreen: point), from: nil)
        guard view.visibleRect.contains(location) else { return nil }
        let text = view.string as NSString
        let index = view.characterIndexForInsertion(at: location)
        let selection = view.selectedRange()
        if selection.length > 0, selection.location <= index, index <= NSMaxRange(selection) {
            guard selection.length <= limit, NSMaxRange(selection) <= text.length else { return nil }
            return .selection(text.substring(with: selection))
        }
        guard !selectionOnly else { return nil }
        // An insertion index can fall after the glyph on its right half.
        for i in [index, index - 1] where i >= 0 && i < text.length {
            let glyph = text.rangeOfComposedCharacterSequence(at: i)
            let rect = view.firstRect(forCharacterRange: glyph, actualRange: nil)
            guard rect.insetBy(dx: -1, dy: -2).contains(point) else { continue }
            let range = contextRange(i, length: text.length)
            return .position(text.substring(with: range), i - range.location)
        }
        return nil
    }

    @MainActor static func localBounds(_ view: NSTextView, at point: CGPoint, target: LookupTarget) -> CGRect? {
        guard let window = view.window else { return nil }
        let location = view.convert(window.convertPoint(fromScreen: point), from: nil)
        let text = view.string as NSString
        let index = view.characterIndexForInsertion(at: location)
        for i in [index, index - 1] {
            if let r = target.hitRange(in: text, offset: i) {
                return view.firstRect(forCharacterRange: r, actualRange: nil)
            }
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

    private static func selection(_ node: AXUIElement, _ point: CGPoint, index: Int?) -> LookupSample? {
        guard let r = range(attribute(node, kAXSelectedTextRangeAttribute)), r.length > 0 else { return nil }
        if let index {
            guard index >= r.location, index <= NSMaxRange(r) else { return nil }
        } else {
            var raw = CFRange(location: r.location, length: r.length)
            var bounds = CGRect.zero
            guard let param = AXValueCreate(.cfRange, &raw),
                  let box = attribute(node, kAXBoundsForRangeParameterizedAttribute, param),
                  CFGetTypeID(box) == AXValueGetTypeID(), AXValueGetValue(box as! AXValue, .cgRect, &bounds),
                  bounds.insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        }
        guard r.length <= limit else { return .selection("") }
        guard let text = string(node, r) ?? attribute(node, kAXSelectedTextAttribute) as? String,
              text.utf16.count == r.length else { return nil }
        return .selection(text)
    }

    /// Screen coordinates here are Quartz points, with origin at the upper left
    /// of the primary display. No screenshots, synthetic copy events or clipboard reads.
    static func external(at point: CGPoint, pid: pid_t, selectionOnly: Bool, custom: String?, screenHeight: CGFloat) -> (LookupTarget, CGRect?)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        var cursor: AXUIElement? = hit
        var candidates: [(AXUIElement, String)] = []
        for _ in 0..<6 {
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
        var location = point
        guard let parameter = AXValueCreate(.cgPoint, &location) else { return nil }
        var hitText: (AXUIElement, LookupSample, Int)?
        var labelFallback: LookupSample?
        for (node, role) in candidates {
            let index = range(attribute(node, kAXRangeForPositionParameterizedAttribute, parameter))?.location
            if let selected = selection(node, point, index: index) {
                return LookupTarget.resolve(selected, custom: custom).map { ($0, nil) }
            }
            guard !selectionOnly, hitText == nil else { continue }
            if let index, let n = attribute(node, kAXNumberOfCharactersAttribute) as? Int, index < n, n <= Int32.max {
                let context = contextRange(index, length: n)
                if let text = string(node, context) { hitText = (node, .position(text, index - context.location), context.location) }
            }
            // Some read-only labels expose their entire short string but no
            // character geometry. Use the label, never an arbitrary focused field.
            if hitText == nil, role == kAXStaticTextRole,
               let label = attribute(node, kAXValueAttribute) as? String, label.utf16.count <= 240 {
                if let index, index < label.utf16.count { hitText = (node, .position(label, index), 0) }
                else { labelFallback = .selection(label) }
            }
        }
        guard let (node, sample, base) = hitText else {
            return labelFallback.flatMap { LookupTarget.resolve($0, custom: custom) }.map { ($0, nil) }
        }
        guard let target = LookupTarget.resolve(sample, custom: custom) else { return nil }
        if case .position(let text, let index) = sample,
           let r = target.hitRange(in: text as NSString, offset: index) {
            var raw = CFRange(location: r.location + base, length: r.length)
            var rect = CGRect.zero
            if let arg = AXValueCreate(.cfRange, &raw),
               let box = attribute(node, kAXBoundsForRangeParameterizedAttribute, arg),
               CFGetTypeID(box) == AXValueGetTypeID(), AXValueGetValue(box as! AXValue, .cgRect, &rect) {
                rect.origin.y = screenHeight - rect.maxY
                return (target, rect)
            }
        }
        return (target, nil)
    }
}
