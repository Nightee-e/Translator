import AppKit
import NaturalLanguage
import CoreServices

/// The range's origin is always the beginning of the sample, in UTF-16.
enum LookupSample: Sendable {
    case selection(String)
    case position(String, Int)
}

struct LookupTarget: Equatable, Sendable {
    let text: String
    let direction: Direction
    let word: Bool
    let range: NSRange
    let sentence: String?
    let sentenceRange: NSRange?

    private static let english = try! NSRegularExpression(pattern: #"[\p{Latin}\p{M}0-9]+(?:['’‐‑-][\p{Latin}\p{M}0-9]+)*"#)
    private static func direction(_ value: String) -> Direction {
        value.range(of: #"\p{Han}"#, options: .regularExpression) == nil ? .enToZh : .zhToEn
    }

    private static func trimmed(_ text: NSString, in span: NSRange) -> NSRange? {
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let left = text.rangeOfCharacter(from: content, range: span)
        guard left.location != NSNotFound else { return nil }
        let right = text.rangeOfCharacter(from: content, options: .backwards, range: span)
        return NSRange(location: left.location, length: NSMaxRange(right) - left.location)
    }

    static func resolve(_ sample: LookupSample, custom: String? = nil) -> Self? {
        switch sample {
        case .selection(let value):
            let raw = value as NSString
            guard raw.length <= 4096, let r = trimmed(raw, in: NSRange(location: 0, length: raw.length)) else { return nil }
            return make(raw, range: r, sentence: nil)
        case .position(let context, let offset):
            let source = context as NSString
            guard offset >= 0, offset < source.length, source.length <= 4096 else { return nil }
            let glyph = source.rangeOfComposedCharacterSequence(at: offset)
            let char = source.substring(with: glyph)
            guard char.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
            let row = source.lineRange(for: glyph)
            let line = source.substring(with: row), point = glyph.location - row.location
            let dir = direction(char)
            let chosen: NSRange
            if let custom, let matcher = try? Terminology(direction: dir, custom: parseTerms(custom, direction: dir)),
               let hit = matcher.plan(line).hits.first(where: { NSLocationInRange(point, $0.range) }) {
                chosen = hit.range
            } else {
                // AppKit supplies the native double-click boundary. Only extend
                // it for a dictionary entry that actually encloses the hit.
                let native = NSAttributedString(string: line).doubleClick(at: point)
                let lexical = dir == .enToZh ? english.matches(in: line, range: NSRange(location: 0, length: row.length))
                    .first(where: { NSLocationInRange(point, $0.range) })?.range : nil
                let base = lexical ?? native
                let dcs = DCSGetTermRangeInString(nil, line as CFString, point)
                if dcs.location >= 0, dcs.location <= base.location, dcs.length > base.length,
                   dcs.length <= 80, dcs.location + dcs.length <= row.length,
                   dcs.location + dcs.length >= NSMaxRange(base),
                   NSLocationInRange(point, base) {
                    let phrase = NSRange(location: dcs.location, length: dcs.length)
                    let value = (line as NSString).substring(with: phrase)
                    let valid = value.rangeOfCharacter(from: CharacterSet(charactersIn: ".?!;。！？；\n")) == nil
                    chosen = valid && (value.contains(" ") || dir == .zhToEn) ? phrase : base
                } else { chosen = base }
            }
            guard chosen.location != NSNotFound, NSLocationInRange(point, chosen),
                  NSMaxRange(chosen) <= row.length else { return nil }
            let index = String.Index(utf16Offset: point, in: line)
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.setLanguage(direction(line) == .zhToEn ? .simplifiedChinese : .english)
            tokenizer.string = line
            let token = NSRange(tokenizer.tokenRange(at: index), in: line)
            let sentence = trimmed(source, in: NSRange(location: row.location + token.location, length: token.length))
            return make(source, range: NSRange(location: row.location + chosen.location, length: chosen.length),
                        sentence: sentence)
        }
    }

    private static func make(_ source: NSString, range: NSRange, sentence: NSRange?) -> Self? {
        let text = source.substring(with: range)
        guard text.rangeOfCharacter(from: .letters) != nil else { return nil }
        let dir = direction(text)
        let whole = NSRange(location: 0, length: range.length)
        let word: Bool
        if text.count > 64 { word = false }
        else if dir == .enToZh { word = english.firstMatch(in: text, range: whole)?.range == whole }
        else { word = NSAttributedString(string: text).doubleClick(at: 0) == whole }
        let more = sentence.flatMap { s -> NSRange? in
            guard s.length <= 1024, NSIntersectionRange(s, range) == range,
                  source.substring(with: s).trimmingCharacters(in: .punctuationCharacters) != text else { return nil }
            return s
        }
        return Self(text: text, direction: dir, word: word, range: range,
                    sentence: more.map { source.substring(with: $0) }, sentenceRange: more)
    }

    var fullSentence: Self? {
        guard let sentence, let sentenceRange else { return nil }
        return Self(text: sentence, direction: Self.direction(sentence), word: false,
                    range: sentenceRange, sentence: nil, sentenceRange: nil)
    }
}

/// Dictionary Services returns one plain-text record. Keep it in memory only.
struct LookupEntry: Sendable {
    let pronunciation: String?
    let grammar: String?
    let definition: String?
    let usages: [Term]
    let related: [Term]
    let example: Term?

    // Original, bilingual examples give short dictionary entries some context.
    private static let examples: [(String, String, String, String)] = [
        ("electrode", "电极", "Which electrode did you replace?", "你换了哪一支电极？"),
        ("voltage", "电压", "The voltage dropped under load.", "带载时电压下降了。"),
        ("current", "电流", "The current stayed constant.", "电流保持恒定。"),
        ("charge", "电荷", "The particles carry a positive charge.", "这些粒子带正电。"),
        ("potential", "电位", "We recorded the electrode potential.", "我们记录了电极电位。"),
        ("impedance", "阻抗", "The impedance varies with frequency.", "阻抗随频率而变化。"),
        ("overpotential", "过电位", "The plot shows a lower overpotential.", "图中显示过电位较低。"),
        ("electrolyte", "电解液", "We used the same electrolyte in both cells.", "两个电池用的是同一种电解液。"),
        ("electrocatalyst", "电催化剂", "We compared two electrocatalysts.", "我们比较了两种电催化剂。"),
        ("solution", "溶液", "The solution turned blue.", "溶液变蓝了。"),
        ("separator", "隔膜", "The separator was intact.", "隔膜完好无损。"),
        ("interface", "界面", "A thin film formed at the interface.", "界面处形成了一层薄膜。"),
        ("cache", "缓存", "Clear the cache and refresh the page.", "清空缓存并刷新页面。"),
        ("deadlock", "死锁", "Both threads are stuck in a deadlock.", "两个线程都陷入了死锁。")
    ]

    static func read(_ target: LookupTarget, professional: Bool) -> Self? {
        guard target.word else { return nil }
        let text = target.text
        let raw = DCSCopyTextDefinition(nil, text as CFString, CFRange(location: 0, length: text.utf16.count))?
            .takeRetainedValue() as String? ?? ""
        return parse(raw, for: target, professional: professional)
    }

    /// Dictionary Services supplies plain text. Keep unfamiliar formats
    /// intact, and only separate fields with an unambiguous boundary.
    static func parse(_ record: String, for target: LookupTarget, professional: Bool) -> Self {
        let text = target.text
        var raw = record.trimmingCharacters(in: .whitespacesAndNewlines)
        var pronunciation: String?
        var grammar: String?
        var usages = [Term]()
        let parts = ["noun", "verb", "adjective", "adverb", "pronoun", "preposition",
                     "conjunction", "exclamation", "transitive verb", "intransitive verb"]
        if let range = raw.range(of: #"\|[^|\n]{1,96}\|"#, options: .regularExpression),
           raw[..<range.lowerBound].trimmingCharacters(in: .whitespaces).lowercased() == text.lowercased() {
            pronunciation = String(raw[range])
            raw = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else if target.direction == .zhToEn, raw.hasPrefix(text + " ") {
            let body = String(raw.dropFirst(text.count + 1))
            if let space = body.firstIndex(of: " "),
               body[..<space].range(of: #"^[\p{Latin}\p{M}’'·-]+$"#, options: .regularExpression) != nil {
                let rest = String(body[body.index(after: space)...])
                if parts.contains(where: { rest.hasPrefix($0 + " ") || rest.hasPrefix("A. " + $0 + " ") }) {
                    pronunciation = String(body[..<space])
                    raw = rest
                }
            }
        }
        if let part = parts.first(where: { raw.hasPrefix($0 + " ") }) {
            grammar = part
            raw = String(raw.dropFirst(part.count + 1))
        }
        if target.direction == .zhToEn && grammar != nil {
            let sections = raw.components(separatedBy: "▸")
            for section in sections.dropFirst() {
                let pair = section.split(separator: " ", maxSplits: 1)
                guard pair.count == 2, pair[0].range(of: #"\p{Han}"#, options: .regularExpression) != nil,
                      pair[1].first?.isASCII == true, !section.contains("\n") else { usages = []; break }
                usages.append(Term(source: String(pair[0]), target: pair[1].trimmingCharacters(in: .whitespaces)))
            }
            if !usages.isEmpty { raw = sections[0] }
        }
        let detail = raw.replacingOccurrences(of: #"\s*▸"#, with: "\n▸ ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([①-⑳]|[A-Z]\. (?:noun|verb|adjective|adverb)|PHRASAL VERBS)"#,
                                  with: "\n$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let related = professional ? parseTerms(Terminology.builtIn, direction: target.direction).filter {
            let key = $0.source.lowercased(), term = text.lowercased()
            guard key != term else { return false }
            return target.direction == .enToZh ? key.split(whereSeparator: { !$0.isLetter }).contains(Substring(term)) : key.contains(term)
        } : []
        let example = professional ? examples.first { $0.0 == text.lowercased() || $0.1 == text } : nil
        return LookupEntry(pronunciation: pronunciation, grammar: grammar,
                           definition: detail.isEmpty ? nil : detail, usages: usages,
                           related: Array(related.prefix(3)), example: example.map { Term(source: $0.2, target: $0.3) })
    }
}

/// Movement resets the dwell clock. A held drag may only resolve a selection.
struct LookupPress {
    enum Step { case lookup, sentence }
    static let delay = 0.42, expand = 1.12
    private(set) var anchor: CGPoint
    private(set) var moved = false
    private var start: TimeInterval
    private var shown = false
    private var expanded = false
    var autoSentence = false

    init(point: CGPoint, at now: TimeInterval) { anchor = point; start = now }

    mutating func sample(_ point: CGPoint, at now: TimeInterval, forceClick: Bool = false) -> Step? {
        if hypot(point.x - anchor.x, point.y - anchor.y) > 6 {
            anchor = point; start = now; moved = true
            if shown { expanded = true }
        }
        if forceClick { expanded = true }
        if !shown, (forceClick && !moved) || now - start >= Self.delay { shown = true; return .lookup }
        if autoSentence, shown, !expanded, now - start >= Self.expand { expanded = true; return .sentence }
        return nil
    }
}
