import Foundation

@main @MainActor private final class ProfessionalEvaluation {
    private var failures = 0
    private var transport = 0
    private var requests = 0
    private let prefs = MemoryPreferences()
    private lazy var engine = Engine(defaults: prefs, readCredential: { "" }, writeCredential: { _ in },
        transport: { [unowned self] _ in self.transport += 1; throw CoreError.message("禁止云传输") },
        offline: { [unowned self] text, direction, plan in
            self.requests += 1
            return try await Engine.translateLocal(text, direction, plan)
        })

    private func check(_ value: Bool, _ label: String) {
        if !value { failures += 1; print("\n- 失败 · \(label)\n") }
    }

    private func corpus(_ d: Direction) async throws {
        print("\n## 原始 Apple 与专业模式 · \(d.rawValue)\n")
        print("| 原词 | Apple 单译 | 本地查词 | 例句 | Apple 整句 | 专业翻译 |")
        print("|---|---|---|---|---|---|")
        var basic = 0, improved = 0, solo = 0, dictionary = 0
        for (term, sentence) in OfflineCorpus.domain {
            let source = term.source(d), expected = term.target(d), line = sentence.source(d)
            let simple = try await Engine.appleTranslate(source, d)
            let baseline = try await Engine.appleTranslate(line, d)
            let word = try await engine.translate(source, direction: d)
            let value = try await engine.translate(line, direction: d)
            func matches(_ text: String) -> Bool {
                if d == .enToZh { return text.contains(expected) }
                let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: expected) + #"\b"#
                return text.range(of: pattern, options: .regularExpression) != nil
            }
            if matches(simple) { solo += 1 }
            if matches(baseline) { basic += 1 }
            if word.text == expected && word.provider.hasPrefix("本地专业词典") { dictionary += 1 }
            if matches(value.text) && value.provider.contains("· 专业") { improved += 1 }
            print("| \(source) | \(simple) | \(word.text) | \(line) | \(baseline) | \(value.text) |")
        }
        let n = OfflineCorpus.domain.count
        print("\n- 单词命中指定译法 · Apple \(solo)/\(n)，本地查词 \(dictionary)/\(n)")
        print("- 句中命中指定译法 · Apple \(basic)/\(n)，专业模式 \(improved)/\(n)")
        check(dictionary == n && improved == n, "专业词覆盖不完整")
    }

    private func extra() async throws {
        print("\n## 扩展句、数值与歧义对照\n")
        print("| 原文 | 译文 | 来源 | 核对 |\n|---|---|---|---|")
        typealias Trial = (String, [String])
        let forward: [Trial] = [
            ("Use two reference electrodes and one counter electrode.", ["参比电极", "对电极"]),
            ("The charge-transfer resistance fell by 18% after 20 cycles.", ["电荷转移电阻", "18%", "20"]),
            ("The current density was 2.50 ± 0.05 mA/cm² at 25 °C.", ["电流密度","2.50","±","0.05","mA/cm²","25"]),
            ("Do not polish the counter electrode.", ["对电极","不"]),
            ("Compare the ionic conductivity of the solid electrolyte with that of the liquid electrolyte.", ["离子电导率","固态电解质","电解液"]),
            ("Use X-ray diffraction to study the crystal structure.", ["X射线衍射","晶体结构"]),
            ("The grain boundary affects the tensile strength.", ["晶界","抗拉强度"]),
            ("The lithium-ion battery retained 92% of its specific capacity.", ["锂离子电池","比容量","92%"]),
            ("A cache hit prevented a race condition in the event loop.", ["缓存命中","竞态条件","事件循环"]),
            ("The open circuit voltage changed from 3.7 V to 3.2 V.", ["开路电压","3.7","3.2"]),
            ("Repeat the unit test and the integration test.", ["单元测试","集成测试"]),
            ("A separator divides the columns of this file.", []),
            ("The hikers found a cache of food.", []),
            ("The battery powers the screen. Change the separator in the file.", []),
            ("The user interface has three buttons.", [])
        ]
        let reverse: [Trial] = [
            ("用参比电极测量工作电极的开路电位。", ["reference electrode","working electrode","open-circuit potential"]),
            ("请在25 °C下测量固态电解质的离子电导率。", ["25","solid electrolyte","ionic conductivity"]),
            ("不要把析氢反应和析氧反应混淆。", ["hydrogen evolution reaction","oxygen evolution reaction"]),
            ("电流密度为10 mA/cm²。", ["current density","10","mA/cm²"]),
            ("锂离子电池的容量保持率达到95%。", ["lithium-ion battery","capacity retention","95%"]),
            ("通过循环伏安法测定双电层电容。", ["cyclic voltammetry","double-layer capacitance"]),
            ("用铂丝作为对电极，并记录电荷转移电阻。", ["counter electrode","charge transfer resistance"]),
            ("晶界对材料的热导率有何影响？", ["grain boundary","thermal conductivity"]),
            ("这次回归测试发现了一个内存泄漏。", ["regression test","memory leak"]),
            ("我们在事件循环中发现了竞态条件。", ["event loop","race condition"]),
            ("保持扫描速率恒定，然后测量阻抗。", ["scan rate","impedance"]),
            ("请在使用前对电极进行清洗。", []),
            ("温度对电极的影响有多大？", []),
            ("朋友之间消除了隔膜。", []),
            ("我们需要一对电极。", [])
        ]
        for (d, group) in [(Direction.enToZh, forward), (.zhToEn, reverse)] {
            for (source, expected) in group {
                let response = try await engine.translate(source, direction: d)
                let applied = response.provider.contains("· 专业")
                let passed = expected.isEmpty
                    ? response.provider.hasPrefix("Apple 离线（") && !response.text.lowercased().contains("counter electrode")
                    : applied && expected.allSatisfy { response.text.localizedCaseInsensitiveContains($0) }
                if !passed { failures += 1 }
                print("| \(source) | \(response.text) | \(response.provider) | \(passed ? "通过" : "复核") |")
            }
        }
    }

    private func paragraphs() async throws {
        print("\n## 多段实验记录及图像识别\n")
        for direction in Direction.allCases {
            let english = direction == .enToZh
            let terms = english ? ["参比电极", "工作电极", "阻抗"] : ["reference electrode", "working electrode", "impedance"]
            for size in [8, 48] {
                let ids = (0..<size).map { String(6200 + $0) }
                let text = ids.map { id in
                    english ? "Sample \(id): Check the reference electrode and measure the impedance of the working electrode."
                            : "样品\(id)，检查参比电极并测量工作电极的阻抗。"
                }.joined(separator: "\n")
                let reply = try await engine.translate(text, direction: direction)
                let lower = reply.text.lowercased()
                let actual = lower.split { !$0.isASCII || !$0.isNumber }.map(String.init)
                let counts = terms.map { lower.components(separatedBy: $0).count - 1 }
                print("- \(direction.rawValue) · \(size) 段 · \(actual.count) 个编号 · \(terms) 对应次数 \(counts) · \(reply.provider)")
                print("  - 译文开头「\(reply.text.prefix(100).replacingOccurrences(of: "\n", with: " "))」")
                check(counts.allSatisfy { $0 == size } && ids == actual && reply.provider.contains("· 专业"),
                      "多段翻译遗漏术语或样品编号")
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            let source = english ? "Check the counter electrode at 25 °C." : "测量对电极的阻抗。"
            try OCRFixture.draw(source, at: url)
            let recognized = try await TextCapture.recognizeImage(at: url)
            let result = try await engine.translate(recognized, direction: direction)
            print("- 图片「\(source)」识别为「\(recognized)」，译文「\(result.text)」")
            check(source.filter { !$0.isWhitespace } == recognized.filter { !$0.isWhitespace } &&
                  result.text.localizedCaseInsensitiveContains(english ? "对电极" : "counter electrode"),
                  "识别与术语翻译")
        }
    }

    private func model() async throws {
        let model = Model(engine: engine)
        for (source, expected) in [("The catalyst speeds up the oxygen evolution reaction.", "析氧反应"),
                                   ("催化剂加速了析氧反应。", "oxygen evolution reaction")] {
            if source.first == "催" { model.swapLanguages() }
            model.input = source
            model.translate()
            while model.busy { try await Task.sleep(for: .milliseconds(5)) }
            print("- 文本面板模型「\(model.input)」→「\(model.output)」，\(model.provider)")
            check(model.output.localizedCaseInsensitiveContains(expected) && model.provider.contains("· 专业"),
                  "文本面板双向专业翻译")
        }
    }

    private func custom() async throws {
        print("\n## 自定义术语、缓存和回退\n")
        let pair = BilingualPair("Inspect the reference electrode.", "检查参比电极。")
        for d in Direction.allCases {
            let markers = d == .enToZh ? ["参照极甲", "参照极乙"] : ["reference sensor A", "reference sensor B"]
            for marker in markers {
                engine.terms = d == .enToZh ? "reference electrode=\(marker)" : "\(marker)=参比电极"
                let result = try await engine.translate(pair.source(d), direction: d)
                let cached = try await engine.translate(pair.source(d), direction: d)
                print("- \(pair.source(d)) → \(result.text)")
                check(result.text.localizedCaseInsensitiveContains(marker) && !result.provider.contains("缓存")
                      && cached.text == result.text && cached.provider.contains("缓存"), "双向自定义术语与缓存")
            }
            engine.professional = false
            let plain = try await engine.translate(pair.source(d), direction: d)
            check(!markers.contains { plain.text.localizedCaseInsensitiveContains($0) } &&
                  !plain.provider.contains("· 专业"), "关闭后不应保留自定义术语")
            engine.professional = true
        }
        engine.terms = ""
        engine.cloudEnabled = true
        let result = try await engine.translate("Check the counter electrode.", direction: .enToZh)
        check(result.text.contains("对电极") && result.provider.contains("尚未保存"), "缺少密钥时应用本地术语")
        engine.cloudEnabled = false
        print("- 无密钥回退 → \(result.text)")
    }

    private func run() async throws {
        print("# 离线专业翻译实测\n")
        print("Apple 基线直接调用已安装的模型。专业模式使用应用引擎和本地术语表。命中指定译法只反映术语一致性。")
        for d in Direction.allCases { try await corpus(d) }
        try await extra()
        try await paragraphs()
        try await model()
        try await custom()
        check(transport == 0 && engine.usage == Usage(), "不允许云端传输或计费")
        print("\n内置 \(Terminology.count) 组术语，专业测试引擎调用本机翻译 \(requests) 次，云端尝试 \(transport) 次，共 \(failures) 项需复核。")
        if failures > 0 { exit(1) }
    }

    static func main() async {
        setbuf(stdout, nil)
        do { try await ProfessionalEvaluation().run() }
        catch { print("失败 · \(error.localizedDescription)"); exit(1) }
    }
}
