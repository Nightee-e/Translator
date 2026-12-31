import Foundation
import AppKit

@main @MainActor struct LookupTests {
    static var count = 0
    static func check(_ ok: Bool, _ name: String) {
        guard ok else { print("FAIL \(name)"); exit(1) }
        count += 1
        print("PASS \(name)")
    }

    /// Use a real text view without ordering its window on screen. The input
    /// text and the highlight bitmap both belong to this test process.
    static func checkEditor(_ line: String) {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 520, height: 120)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSTextView(frame: frame)
        view.font = NSFont.systemFont(ofSize: 18)
        view.string = line
        window.contentView = view
        let text = line as NSString
        let r = text.range(of: "词典")
        let box = view.firstRect(forCharacterRange: r, actualRange: nil)
        let old = text.range(of: "词典", options: .backwards)
        view.setSelectedRange(old)
        for i in r.location..<NSMaxRange(r) {
            let glyph = view.firstRect(forCharacterRange: NSRange(location: i, length: 1), actualRange: nil)
            let point = CGPoint(x: glyph.maxX - 1, y: glyph.midY)
            let result = LookupReader.local(view, at: point, selectionOnly: false, custom: "")
            check(result?.target.text == "词典" && result?.marks.first?.rect == box && view.selectedRange() == old,
                  "NSTextView hit follows the press without changing the previous selection at \(i)")
        }
        view.setSelectedRange(r)
        let point = CGPoint(x: box.midX, y: box.midY)
        let selected = LookupReader.local(view, at: point, selectionOnly: true, custom: "")
        check(selected?.target.text == "词典" && selected?.target.sentence == nil && selected?.marks.first?.rect == box,
              "NSTextView selected text keeps highlight geometry")
        let origin = CGPoint(x: box.minX - 8, y: box.minY - 8)
        let marker = LookupHighlightView(frame: CGRect(x: 0, y: 0, width: box.width + 16, height: box.height + 16))
        marker.update(selected?.marks ?? [], origin: origin)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(marker.bounds.width.rounded(.up)),
                                           pixelsHigh: Int(marker.bounds.height.rounded(.up)), bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            check(false, "highlight bitmap is available")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.clear(marker.bounds)
        marker.draw(marker.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let yellow = bitmap.colorAt(x: 7, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        check((yellow?.redComponent ?? 0) > 0.9 && (yellow?.greenComponent ?? 0) > 0.9 &&
              (yellow?.blueComponent ?? 1) < 0.25 && (yellow?.alphaComponent ?? 0) > 0.95,
              "highlight draws opaque yellow beside the glyphs")
        check(bitmap.colorAt(x: 1, y: bitmap.pixelsHigh / 2)?.alphaComponent == 0 &&
              marker.hitTest(.zero) == nil, "highlight stays transparent outside and ignores clicks")
    }

    static func main() async throws {
        setbuf(stdout, nil)
        let origin = CGPoint(x: 60, y: 90)
        var press = LookupPress(point: origin, at: 0)
        check(press.sample(origin, at: 0.18) == nil, "short tap")
        check(press.sample(origin, at: 0.44) == .lookup, "stationary hold")
        check(press.sample(origin, at: 0.85) == nil, "one lookup per hold")
        check(press.sample(origin, at: 1.15) == nil, "ordinary press keeps the original word by default")
        press.autoSentence = true
        check(press.sample(origin, at: 1.2) == .sentence, "optional continuous hold")
        var force = LookupPress(point: origin, at: 0)
        force.autoSentence = true
        check(force.sample(origin, at: 0.12, forceClick: true) == .lookup, "force click before timer")
        check(force.sample(origin, at: 0.13, forceClick: true) == nil, "ignore repeated stage two")
        check(force.sample(origin, at: 1.4) == nil, "force click never changes to sentence")
        var drag = LookupPress(point: origin, at: 0)
        check(drag.sample(.zero, at: 0.6) == nil && drag.moved, "drag resets timer")
        check(drag.sample(.zero, at: 1.08) == .lookup, "drag and dwell")

        func at(_ line: String, _ part: String, custom: String? = "") -> LookupTarget? {
            let index = (line as NSString).range(of: part).location
            return LookupTarget.resolve(.position(line, index), custom: custom)
        }
        func select(_ text: String) -> LookupTarget? { LookupTarget.resolve(.selection(text)) }
        let sample = "Check the electrode. Then measure the voltage."
        let term = at(sample, "ectrode")
        check(term?.word == true && term?.text == "electrode", "word under cursor")
        check(LookupTarget.resolve(.position("electrode electrode", 13))?.range.location == 10, "highlight correct occurrence")
        check(term?.fullSentence?.text == "Check the electrode.", "first sentence")
        check(at(sample, "voltage")?.fullSentence?.text == "Then measure the voltage.", "second sentence")
        check(at("👋 👋 The electrode.", "electrode")?.text == "electrode", "UTF-16 offset")
        check(at("Check a reference electrode.", "electrode")?.text == "reference electrode", "full technical phrase")
        check(at("The sample holder is clean.", "holder", custom: "sample holder=样品架")?.text == "sample holder", "custom phrase")
        check(at("检查参比电极。然后测量电压。", "比")?.text == "参比电极", "Chinese terminology")
        check(at("检查参比电极。然后测量电压。", "电压")?.fullSentence?.text == "然后测量电压。", "Chinese sentence")
        check(select("检查工作电极。")?.direction == .zhToEn && select("检查工作电极。")?.word == false, "Chinese selection")
        check(select("学习")?.word == true, "Chinese word")
        check(select("take care of")?.word == false && select("take care of")?.sentence == nil, "selection stays selected")
        check(at("Please take care of it.", "take")?.text == "take care of", "dictionary phrase under cursor")
        check(at("Look up the word.", "Look")?.word == false, "phrasal verb goes to translation")
        check(select("don't")?.word == true && select("well-known")?.word == true, "apostrophe and hyphen")
        check(select("  ") == nil && select("😀") == nil && select(String(repeating: "a", count: 4097)) == nil, "ignore empty or oversized samples")
        check(at("test text", " ") == nil && LookupTarget.resolve(.position("Hi", 99)) == nil, "ignore space or invalid position")
        let screen = CGRect(x: -1440, y: 60, width: 1410, height: 760)
        for point in [CGPoint(x: -1438, y: 818), CGPoint(x: -45, y: 86)] {
            let rect = LookupPanel.placement(at: point, frame: screen, height: 382, above: point.y < screen.midY)
            check(screen.contains(rect) && !rect.contains(point), "secondary screen edges")
        }

        let sentenceLabel = "在 Apple 原生词典里查词，随后再打开词典。"
        checkEditor(sentenceLabel)
        let raw = sentenceLabel as NSString
        let expected = raw.range(of: "词典")
        let lastMatch = raw.range(of: "词典", options: .backwards)
        let font = NSFont.systemFont(ofSize: 16)
        let labelWidth = ceil(raw.size(withAttributes: [.font: font]).width)
        let frame = CGRect(x: 100, y: 100, width: labelWidth, height: 22)
        let layout = LookupTextLayout(text: sentenceLabel, frame: frame, font: font)!
        for i in [expected.location, expected.location + 1, lastMatch.location, lastMatch.location + 1] {
            let glyph = layout.rect(NSRange(location: i, length: 1))!
            let p = CGPoint(x: glyph.maxX - 0.5, y: glyph.midY)
            let answer = LookupReader.resolveLabel(sentenceLabel, point: p, hint: nil, selected: nil,
                                                   dragging: false, custom: "", rect: layout.rect)
            let wanted = i >= lastMatch.location ? lastMatch : expected
            check(answer?.target.text == "词典" && answer?.target.range == wanted && answer?.marks.first?.rect == layout.rect(wanted),
                  "native Chinese token and exact highlight at \(i)")
            let selected = LookupReader.resolveLabel(sentenceLabel, point: p, hint: i + 1, selected: "词典",
                                                     dragging: false, custom: "", rect: layout.rect)
            check(selected?.marks.first?.rect == layout.rect(wanted) && selected?.target.sentence == nil,
                  "explicit selection on intended occurrence at \(i)")
        }
        let glyph = layout.rect(expected)!
        let pressed = CGPoint(x: glyph.midX, y: glyph.midY)
        let unrelated = LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: 1, selected: "Apple",
                                                  dragging: false, custom: "", rect: layout.rect)
        check(unrelated?.target.text == "词典", "ignore an old selection elsewhere")
        let labelOnly = LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: nil, selected: sentenceLabel,
                                                 dragging: false, custom: "", rect: layout.rect)
        check(labelOnly?.target.text == "词典", "an unverified full label cannot override the word")
        check(labelOnly?.fullSentence?.marks.first?.rect == layout.rect(NSRange(location: 0, length: raw.length)),
              "expanding to a sentence recalculates the highlight")
        check(LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: nil, selected: sentenceLabel,
                                        dragging: true, custom: "", rect: layout.rect)?.target.text == sentenceLabel,
              "intentionally dragging the whole label still works")
        check(LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: expected.location, selected: nil,
                                        dragging: false, custom: "", rect: { _ in frame }) == nil,
              "reject full paragraph bounds masquerading as glyph geometry")
        check(LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: nil, selected: "词典",
                                        dragging: true, custom: "", rect: { _ in frame }) == nil,
              "reject full paragraph bounds for a two-character selection")
        check(LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: nil, selected: nil,
                                        dragging: false, custom: "", rect: { _ in nil }) == nil, "no whole-label substitution")
        check(LookupReader.resolveLabel(sentenceLabel, point: pressed, hint: nil, selected: nil,
                                        dragging: true, custom: "", rect: layout.rect) == nil, "drag requires a selection")
        let mixed = "abc词典xyz" as NSString
        func wrapped(_ r: NSRange) -> CGRect? {
            var rect = CGRect.null
            for i in r.location..<NSMaxRange(r) {
                rect = rect.union(CGRect(x: i % 4 * 14, y: i / 4 * 20, width: 14, height: 20))
            }
            return rect
        }
        let pieces = LookupGeometry.fragments(mixed.range(of: "词典"), text: mixed, rect: wrapped)
        check(pieces.map(\.text) == ["词","典"] && pieces.allSatisfy { $0.rect.width == 14 },
              "a wrapped word has two precise highlights")
        let inset = LookupTarget.resolve(.selection("  词典  "))
        check(inset?.range == NSRange(location: 2, length: 2), "keep offsets when trimming a selection")

        let prefs = MemoryPreferences()
        prefs.set(true, forKey: "cloud")
        var sent = 0
        let engine = Engine(defaults: prefs, readCredential: { "fixture" }, writeCredential: { _ in },
                            transport: { _ in sent += 1; throw CoreError.message("offline") },
                            offline: Engine.translateLocal)
        let definition = LookupEntry.read(term!, professional: true)
        check(definition?.definition?.isEmpty == false, "Dictionary Services entry")
        check(definition?.related.contains(where: { $0.target == "参比电极" }) == true, "related terms")
        check(definition?.example?.target.contains("电极") == true, "professional example")
        check(LookupEntry.read(term!, professional: false)?.example == nil, "respect professional switch")
        check(LookupEntry.read(select("test run")!, professional: true) == nil, "phrases bypass dictionary")
        let word = try await engine.preview(term!.text, direction: term!.direction, spoken: false)
        check(word.text.contains("电极"), "Apple word translation")
        let phrase = try await engine.preview("reference electrode", direction: .enToZh, spoken: false)
        check(phrase.text == "参比电极", "professional translation")
        let sentence = try await engine.preview(term!.fullSentence!.text, direction: .enToZh, spoken: false)
        check(sentence.text.contains("电极"), "Apple sentence translation")
        let zh = try await engine.preview("请检查参比电极。", direction: .zhToEn, spoken: false)
        check(zh.text.localizedCaseInsensitiveContains("reference electrode"), "reverse professional translation")
        check(sent == 0 && engine.usage == Usage(), "no cloud or billing")
        print("\(count) checks passed")
    }
}
