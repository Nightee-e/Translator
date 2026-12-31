import Foundation
import NaturalLanguage
import CoreServices

/// An explicit selection, or bounded text surrounding a UTF-16 hit position.
enum LookupSample: Sendable {
    case selection(String)
    case position(String, Int)
}

struct LookupTarget: Equatable, Sendable {
    let text: String
    let direction: Direction
    let word: Bool
    let sentence: String?

    func hitRange(in context: NSString, offset: Int) -> NSRange? {
        let length = text.utf16.count
        guard offset >= 0, offset < context.length else { return nil }
        let start = max(0, offset - length + 1)
        let span = NSRange(location: start, length: min(context.length, offset + length) - start)
        let r = context.range(of: text, options: .literal, range: span)
        return NSLocationInRange(offset, r) ? r : nil
    }

    private static let english = try! NSRegularExpression(pattern: #"[\p{Latin}\p{M}0-9]+(?:['’‐‑-][\p{Latin}\p{M}0-9]+)*"#)
    private static func direction(_ value: String) -> Direction {
        value.range(of: #"\p{Han}"#, options: .regularExpression) == nil ? .enToZh : .zhToEn
    }

    private static func token(_ text: String, index: String.Index, unit: NLTokenUnit, language: NLLanguage) -> String {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.setLanguage(language)
        tokenizer.string = text
        return String(text[tokenizer.tokenRange(at: index)]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func resolve(_ sample: LookupSample, custom: String? = nil) -> Self? {
        switch sample {
        case .selection(let value):
            return make(value, sentence: nil)
        case .position(let context, let offset):
            let source = context as NSString
            guard offset >= 0, offset < source.length, source.length <= 4096 else { return nil }
            let char = source.rangeOfComposedCharacterSequence(at: offset)
            let charText = source.substring(with: char)
            guard charText.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
            let row = source.lineRange(for: char)
            let line = source.substring(with: row), point = char.location - row.location
            let dir = direction(charText)
            let index = String.Index(utf16Offset: point, in: line)
            let sentence = token(line, index: index, unit: .sentence, language: direction(line) == .zhToEn ? .simplifiedChinese : .english)
            let word: String
            if let custom, let matcher = try? Terminology(direction: dir, custom: parseTerms(custom, direction: dir)),
               let hit = matcher.plan(line).hits.first(where: { NSLocationInRange(point, $0.range) }) {
                word = (line as NSString).substring(with: hit.range)
            } else if let phrase = dictionaryPhrase(line, at: point) {
                word = phrase
            } else if dir == .enToZh {
                guard let hit = english.matches(in: line, range: NSRange(location: 0, length: line.utf16.count))
                    .first(where: { NSLocationInRange(point, $0.range) }) else { return nil }
                word = (line as NSString).substring(with: hit.range)
            } else {
                word = token(line, index: index, unit: .word, language: .simplifiedChinese)
            }
            return make(word, sentence: sentence)
        }
    }

    // The active dictionaries also index multiword entries such as "take care of".
    // Only accept a range containing the pressed character, on this same line.
    private static func dictionaryPhrase(_ line: String, at point: Int) -> String? {
        let range = DCSGetTermRangeInString(nil, line as CFString, point)
        guard range.location >= 0, range.location <= point, range.length > 1, range.length <= 80,
              point < range.location + range.length, range.location + range.length <= line.utf16.count else { return nil }
        let phrase = (line as NSString).substring(with: NSRange(location: range.location, length: range.length))
        guard phrase.contains(" ") || phrase.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
              phrase.rangeOfCharacter(from: CharacterSet(charactersIn: ".?!;。！？；\n")) == nil else { return nil }
        return phrase
    }

    private static func make(_ raw: String, sentence: String?) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf16.count <= 4096, text.rangeOfCharacter(from: .letters) != nil else { return nil }
        let dir = direction(text)
        let word: Bool
        if text.count > 64 { word = false }
        else if dir == .enToZh {
            let range = NSRange(location: 0, length: text.utf16.count)
            word = english.firstMatch(in: text, range: range)?.range == range
        } else {
            word = token(text, index: text.startIndex, unit: .word, language: .simplifiedChinese) == text
        }
        let more = sentence.flatMap {
            $0.utf16.count < 1024 && $0.contains(text) && $0.trimmingCharacters(in: .punctuationCharacters) != text ? $0 : nil
        }
        return Self(text: text, direction: dir, word: word, sentence: more)
    }

    var fullSentence: Self? {
        guard let sentence else { return nil }
        return Self(text: sentence, direction: Self.direction(sentence), word: false, sentence: nil)
    }
}

/// Dictionary Services returns one plain-text record. Keep it in memory only.
struct LookupEntry: Sendable {
    let pronunciation: String?
    let definition: String?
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
        var raw = DCSCopyTextDefinition(nil, text as CFString, CFRange(location: 0, length: text.utf16.count))?
            .takeRetainedValue() as String? ?? ""
        let pronunciation: String?
        if let range = raw.range(of: #"\|[^|\n]{1,96}\|"#, options: .regularExpression),
           raw.distance(from: raw.startIndex, to: range.lowerBound) <= text.count + 4 {
            pronunciation = String(raw[range])
            if raw[..<range.lowerBound].trimmingCharacters(in: .whitespaces).lowercased() == text.lowercased() {
                raw = String(raw[range.upperBound...])
            }
        } else { pronunciation = nil }
        let detail = raw.replacingOccurrences(of: #"\s+([①-⑳]|[A-Z]\. (?:noun|verb|adjective|adverb)|▸|PHRASAL VERBS)"#,
                                             with: "\n$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let related = professional ? parseTerms(Terminology.builtIn, direction: target.direction).filter {
            let key = $0.source.lowercased(), term = text.lowercased()
            guard key != term else { return false }
            return target.direction == .enToZh ? key.split(whereSeparator: { !$0.isLetter }).contains(Substring(term)) : key.contains(term)
        } : []
        let example = professional ? examples.first { $0.0 == text.lowercased() || $0.1 == text } : nil
        return LookupEntry(pronunciation: pronunciation, definition: detail.isEmpty ? nil : detail,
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

    init(point: CGPoint, at now: TimeInterval) { anchor = point; start = now }

    mutating func sample(_ point: CGPoint, at now: TimeInterval, forceClick: Bool = false) -> Step? {
        if hypot(point.x - anchor.x, point.y - anchor.y) > 6 {
            anchor = point; start = now; moved = true
            if shown { expanded = true }
        }
        if !shown, (forceClick && !moved) || now - start >= Self.delay { shown = true; return .lookup }
        if shown, !expanded, now - start >= Self.expand { expanded = true; return .sentence }
        return nil
    }
}
