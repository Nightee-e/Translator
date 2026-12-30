import Foundation

extension IntegrationTests {
    @MainActor static func terminologyTests() async throws {
        let prefs = MemoryPreferences(), service = FixtureService()
        let engine = service.engine(prefs)
        try check(engine.professional && !engine.cloudEnabled, "professional offline defaults")
        for d in Direction.allCases {
            let entries = parseTerms(Terminology.builtIn, direction: d)
            try check(entries.count == Terminology.count && Set(entries.map(\.source)).count == entries.count,
                      "unique dictionary entries \(d.rawValue)")
            for pair in entries {
                let value = try await engine.translate(pair.source, direction: d)
                guard value.text == pair.target && value.provider.contains("本地专业词典") else {
                    throw CoreError.message("dictionary mismatch for \(pair.source): \(value.text)")
                }
            }
            try check(service.offlineCalls == 0 && service.calls.isEmpty, "all \(entries.count) entries work without provider \(d.rawValue)")
        }
        let english = try Terminology(direction: .enToZh, custom: parseTerms("C++=编程语言\nreference electrode=参照极", direction: .enToZh))
        let chinese = try Terminology(direction: .zhToEn, custom: [])
        let plan = english.plan("Check the reference electrodes, C++ and the charge-transfer resistance.")
        try check(plan.hits.map(\.target) == ["参照极","编程语言","电荷转移电阻"], "plural, regex literal, hyphen and custom priority")
        try check(english.plan("ELECTROCHEMICAL IMPEDANCE SPECTROSCOPY").exact == "电化学阻抗谱", "longest case-insensitive phrase")
        try check(english.plan("an impedanceMeter in impedance.csv, `impedance` or https://example.org/impedance").hits.isEmpty, "skip identifiers, file names, code spans and links")
        try check(english.plan("The separator in a CSV file. The battery is charged.").hits.isEmpty, "domain guard is local to the sentence")
        try check(english.plan("A separator protects the battery.").hits.count == 1, "domain hint in the same sentence")
        try check(chinese.plan("对电极进行清洗后，再对电极施加电压。").hits.isEmpty, "preposition in place of counter electrode")
        try check(chinese.plan("请测量对电极的阻抗。").hits.map(\.target) == ["counter electrode","impedance"], "positive counter electrode context")
        try check(chinese.plan("工作电极和工作电极").verified("working electrode") == nil, "missing repeated term is rejected")
        try check(chinese.plan("清空缓存").verified("clear cached data") == nil, "English substring is not a whole term")
        let legacy = plan.marked()
        try check(legacy.restore(legacy.text)?.contains("参照极") == true && legacy.restore(legacy.text + legacy.text) == nil &&
                  legacy.restore("missing marker") == nil, "legacy path restores exactly one copy of each marker")
        let overrides = "reference electrode=参照极"
        engine.terms = overrides
        let custom = try await engine.translate("reference electrode", direction: .enToZh)
        try check(custom.text == "参照极" && !custom.provider.contains("缓存"), "offline exact-match override bypasses stale cache")
        engine.professional = false
        let regular = try await engine.translate("reference electrode", direction: .enToZh)
        try check(regular.text == "LOCAL: reference electrode" && engine.speechHints(for: .zhToEn).isEmpty, "opt out restores ordinary translator")
        let persisted = service.engine(prefs)
        try check(!persisted.professional && persisted.terms == overrides, "preference persistence")
        engine.professional = true
        try check(engine.speechHints(for: .zhToEn).first == "参照极", "user terms lead local speech hints")
        let spoken = SpokenTerms.shared
        try check(spoken.corrected("请检查工作垫及。") == "请检查工作电极。", "constrained matching of Mandarin homophones")
        try check(spoken.corrected("请检查工作电机和电压。") == "请检查工作电机和电压。", "different tones are preserved")
        let plain = try await engine.translate("检查工作垫及", direction: .zhToEn)
        let caption = try await engine.translate("检查工作垫及", direction: .zhToEn, spoken: true)
        try check(plain.text.contains("工作垫及") && caption.text.contains("工作电极") && caption.provider.contains("同音校对"), "speech repair is caption-only")
        try check(SpeechLane.cleanFinal("... Test.") == "Test." && SpeechLane.cleanFinal("...") == "" &&
                  SpeechLane.cleanFinal(".25 V") == ".25 V", "drop orphan punctuation without deleting decimal points")
        var pause = SpeechPause(threshold: 0.75)
        try check(!pause.observe(active: false, seconds: 2) && !pause.observe(active: true, seconds: 1) &&
                  !pause.observe(active: false, seconds: 0.3) && pause.observe(active: false, seconds: 0.5) &&
                  !pause.observe(active: false, seconds: 1), "one boundary per sustained pause after voice")
        try check(engine.usage == Usage() && service.calls.isEmpty, "no cloud or charges")
    }
}
