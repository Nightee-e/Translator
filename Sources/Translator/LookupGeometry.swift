import AppKit
import CoreText

struct LookupMark: Sendable {
    var rect: CGRect
    let text: String
    var font: String? = nil
    var size: CGFloat? = nil
}

struct LookupHit: Sendable {
    let target: LookupTarget
    var marks: [LookupMark]
    var sentenceMarks: [LookupMark] = []
    var fullSentence: Self? {
        guard let sentence = target.fullSentence else { return nil }
        return Self(target: sentence, marks: sentenceMarks)
    }
}

/// Geometry here is in the text provider's coordinate space. Hit tests on
/// external text run in Quartz coordinates (positive y points down).
enum LookupGeometry {
    static func valid(_ r: CGRect) -> Bool {
        !r.isEmpty && !r.isInfinite && r.width.isFinite && r.height.isFinite &&
        r.origin.x.isFinite && r.origin.y.isFinite
    }

    static func index(at p: CGPoint, text: NSString, hint: Int?, rect: (NSRange) -> CGRect?) -> Int? {
        guard text.length > 0 else { return nil }
        let full = NSRange(location: 0, length: text.length)
        // Some providers return the entire element's frame for every range.
        func glyphBox(_ glyph: NSRange) -> CGRect? {
            guard let box = rect(glyph), valid(box), box.width <= box.height * 2.2 else { return nil }
            return box
        }
        // An insertion point refers to an edge. Find the glyph containing
        // the actual press, including on the right half of a final character.
        if let hint, hint >= 0 && hint <= text.length {
            for i in [hint, hint - 1, hint + 1] where NSLocationInRange(i, full) {
                let glyph = text.rangeOfComposedCharacterSequence(at: i)
                guard let box = glyphBox(glyph) else { continue }
                if box.contains(p) { return glyph.location }
            }
        }
        // Some web views expose glyph bounds but no position-to-range API.
        // Locate the line and then the character, never substituting the label.
        var lo = 0, hi = text.length
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let glyph = text.rangeOfComposedCharacterSequence(at: mid)
            guard let box = glyphBox(glyph) else { return nil }
            if box.contains(p) { return glyph.location }
            if p.y < box.minY || (p.y < box.maxY && p.x < box.minX) { hi = glyph.location }
            else { lo = NSMaxRange(glyph) }
        }
        return nil
    }

    /// Split the exact range by visual line. A single enclosing box would
    /// cover unrelated text on both the first and the last line.
    static func fragments(_ range: NSRange, text: NSString,
                          rect: (NSRange) -> CGRect?) -> [LookupMark] {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= text.length else { return [] }
        var output = [LookupMark]()
        var next = range.location
        let end = NSMaxRange(range)
        while next < end && output.count < 24 {
            let first = text.rangeOfComposedCharacterSequence(at: next)
            if text.substring(with: first).rangeOfCharacter(from: .newlines) != nil {
                next = NSMaxRange(first); continue
            }
            let remaining = NSRange(location: next, length: end - next)
            guard let overall = rect(remaining), valid(overall) else { break }
            var upper = end
            if remaining.length > 1, let head = rect(first), valid(head) {
                let last = text.rangeOfComposedCharacterSequence(at: end - 1)
                if let tail = rect(last), abs(head.midY - tail.midY) > head.height * 0.55 {
                    var lo = NSMaxRange(first), hi = end
                    while lo < hi {
                        let m = lo + (hi - lo) / 2
                        let g = text.rangeOfComposedCharacterSequence(at: m)
                        if let b = rect(g), valid(b), abs(head.midY - b.midY) <= head.height * 0.55 {
                            lo = NSMaxRange(g)
                        } else { hi = g.location }
                    }
                    upper = lo
                } else if overall.height > head.height * 1.8 { break }
            }
            guard upper > next else { break }
            let span = NSRange(location: next, length: upper - next)
            guard let box = upper == end ? overall : rect(span), valid(box),
                  box.width <= CGFloat(span.length) * box.height * 2.2 else { return [] }
            output.append(LookupMark(rect: box, text: text.substring(with: span)))
            next = upper
        }
        return output
    }

    static func make(_ target: LookupTarget, text: NSString, p: CGPoint, dragging: Bool,
                     rect: (NSRange) -> CGRect?) -> LookupHit? {
        let marks = fragments(target.range, text: text, rect: rect)
        let tolerance: CGFloat = dragging ? 6 : 1
        guard marks.contains(where: {
            $0.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }) else { return nil }
        let extended = target.sentenceRange.map { fragments($0, text: text, rect: rect) } ?? []
        return LookupHit(target: target, marks: marks, sentenceMarks: extended)
    }
}

/// Last resort for static labels which only expose text and a tight frame.
/// Only use layouts whose line count and height agree with that frame.
struct LookupTextLayout {
    private let rows: [(characters: NSRange, line: CTLine, box: CGRect)]
    private let source: NSString

    init?(text: String, frame: CGRect, font: NSFont) {
        guard LookupGeometry.valid(frame), frame.width >= 4, text.utf16.count <= 4096, !text.isEmpty else { return nil }
        let string = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        source = text as NSString
        var lines: [(NSRange, CTLine, CGFloat)] = []
        var i = 0
        while i < string.length && lines.count < 80 {
            let count = CTTypesetterSuggestLineBreak(typesetter, i, Double(frame.width + 0.75))
            guard count > 0 else { return nil }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: i, length: count))
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            guard width > 0 else { return nil }
            lines.append((NSRange(location: i, length: count), line, width))
            i += count
        }
        guard !lines.isEmpty, i == string.length else { return nil }
        let rowHeight = frame.height / CGFloat(lines.count)
        guard rowHeight >= font.pointSize * 0.98, rowHeight < font.pointSize * 2.05 else { return nil }
        if lines.count == 1, abs(lines[0].2 - frame.width) > max(4, frame.width * 0.09) { return nil }
        rows = lines.enumerated().map { n, run in
            let width = lines.count == 1 ? frame.width : min(frame.width, run.2)
            return (run.0, run.1, CGRect(x: frame.minX, y: frame.minY + CGFloat(n) * rowHeight,
                                        width: width, height: rowHeight))
        }
    }

    func rect(_ range: NSRange) -> CGRect? {
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= source.length else { return nil }
        var result = CGRect.null
        for row in rows {
            let r = NSIntersectionRange(row.characters, range)
            guard r.length > 0 else { continue }
            let left = CTLineGetOffsetForStringIndex(row.line, r.location, nil)
            let right = CTLineGetOffsetForStringIndex(row.line, NSMaxRange(r), nil)
            let scale = row.box.width / CGFloat(CTLineGetTypographicBounds(row.line, nil, nil, nil))
            let part = CGRect(x: row.box.minX + min(left, right) * scale, y: row.box.minY,
                              width: abs(right - left) * scale, height: row.box.height)
            result = result.union(part)
        }
        return result.isNull ? nil : result
    }
}
