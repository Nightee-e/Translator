import Foundation
import AppKit

@main @MainActor struct LookupTests {
    static var count = 0
    static func check(_ ok: Bool, _ name: String) {
        guard ok else { print("FAIL \(name)"); exit(1) }
        count += 1
        print("PASS \(name)")
    }

    static func main() async throws {
        setbuf(stdout, nil)
        let origin = CGPoint(x: 60, y: 90)
        var press = LookupPress(point: origin, at: 0)
        check(press.sample(origin, at: 0.18) == nil, "short tap")
        check(press.sample(origin, at: 0.44) == .lookup, "stationary hold")
        check(press.sample(origin, at: 0.85) == nil, "one lookup per hold")
        check(press.sample(origin, at: 1.15) == .sentence, "continuous hold")
        var force = LookupPress(point: origin, at: 0)
        check(force.sample(origin, at: 0.12, forceClick: true) == .lookup, "force click before timer")
        check(force.sample(origin, at: 0.13, forceClick: true) == nil, "ignore repeated stage two")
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
        check(term?.hitRange(in: "electrode electrode", offset: 13)?.location == 10, "highlight correct occurrence")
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
