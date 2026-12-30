import Foundation
import CoreServices

private func cell(_ s: String) -> String {
    s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ↵ ")
}

// Literal terminology consistency, not semantic accuracy. Avoid matching e.g.
// "cache" in "cached". Alternate spellings and synonyms are left for review.
private func containsTerm(_ text: String, _ target: String, _ d: Direction) -> Bool {
    if d == .enToZh { return text.contains(target) }
    let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: target) + #"\b"#
    return text.range(of: pattern, options: .regularExpression) != nil
}

private func lookup(_ pair: BilingualPair, _ d: Direction) -> (full: Bool, bilingual: Bool) {
    let word = pair.source(d)
    let range = DCSGetTermRangeInString(nil, word as CFString, 0)
    guard range.location == 0, range.length == word.utf16.count,
          let value = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String?,
          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (false, false) }
    // Never log the actual definition.
    return (true, containsTerm(value, pair.target(d), d))
}

@main @MainActor private final class OfflineEvaluation {
    typealias Corpus = OfflineCorpus
    private var failures = 0
    private var transportCalls = 0
    private var appleCalls = 0
    private var latencies: [Double] = []
    private lazy var engine = makeEngine()

    private func makeEngine(credential: String = "") -> Engine {
        let prefs = MemoryPreferences()
        // Preserve an unmodified Apple baseline for the separate A/B evaluation.
        prefs.set(false, forKey: "professional")
        return Engine(defaults: prefs, readCredential: { credential },
               writeCredential: { _ in throw CoreError.message("测试禁止保存密钥") },
               transport: { [unowned self] _ in
                   self.transportCalls += 1
                   throw CoreError.message("测试禁止云翻译")
               }, offline: { [unowned self] text, direction, plan in
                   self.appleCalls += 1
                   return try await Engine.translateLocal(text, direction, plan)
               })
    }

    private func check(_ passed: Bool, _ description: String) {
        if !passed { failures += 1 }
        print("- \(passed ? "通过" : "失败") · \(description)")
    }

    private func translate(_ text: String, _ d: Direction, using other: Engine? = nil,
                           timed: Bool = false) async throws -> String {
        let before = appleCalls
        let t = DispatchTime.now().uptimeNanoseconds
        let value = try await (other ?? engine).translate(text, direction: d)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        guard appleCalls == before + 1, value.provider.hasPrefix("Apple 离线"),
              !value.provider.contains("缓存"), value.text != text else {
            throw CoreError.message("需要新的 Apple 译文，请检查提供方、缓存或原样返回的文本")
        }
        if timed { latencies.append(ms) }
        return value.text
    }

    private func daily(_ d: Direction) async throws {
        print("\n## 日常、歧义与格式 · \(d.rawValue)\n")
        print("| 类型 | 原文 | Apple 译文 |\n|---|---|---|")
        let literals = ["时间": ["9:15"], "数值": ["25.0", "-5.2"],
                        "单位": ["2.50", "±", "0.05", "30", "10", "mA/cm²"],
                        "混排": ["pH", "7.4", "B-12", "0.10", "mol/L", "NaCl"],
                        "标识符": ["sample_id", "run_07.csv"]]
        var missing = [String]()
        for (category, pair) in Corpus.general {
            let input = pair.source(d)
            let result = try await translate(input, d, timed: true)
            let normalized = result.replacingOccurrences(of: "−", with: "-")
            missing += (literals[category] ?? []).filter { !normalized.contains($0) }
            print("| \(category) | \(cell(input)) | \(cell(result)) |")
        }
        print()
        check(missing.isEmpty, "时间、数值、单位及标识符片段核对" +
              (missing.isEmpty ? "通过，负号已归一化" : "，未找到 " + missing.joined(separator: "、")))
    }

    private func terms(_ d: Direction) async throws {
        print("\n## 专业词 · \(d.rawValue)\n")
        print("| 词条 | 指定译法 | 系统词典 | Apple 单独翻译 | 例句 | Apple 整句翻译 |")
        print("|---|---|---|---|---|---|")
        var full = 0, bilingual = 0, solo = 0, contextual = 0
        for (term, context) in Corpus.domain {
            let hit = lookup(term, d)
            let source = term.source(d), target = term.target(d)
            let word = try await translate(source, d, timed: true)
            let line = try await translate(context.source(d), d, timed: true)
            let a = containsTerm(word, target, d), b = containsTerm(line, target, d)
            if hit.full { full += 1 }
            if hit.bilingual { bilingual += 1 }
            if a { solo += 1 }
            if b { contextual += 1 }
            let status = hit.bilingual ? "含指定译法" : hit.full ? "有释义" : "未查到整词"
            print("| \(source) | \(target) | \(status) | \(a ? "" : "△ ")\(cell(word)) | \(context.source(d)) | \(b ? "" : "△ ")\(cell(line)) |")
        }
        let n = Corpus.domain.count
        print("\n- 系统词典整词有释义 \(full)/\(n)，其中可检出指定译法 \(bilingual)/\(n)")
        print("- Apple 单译含指定译法 \(solo)/\(n)，句中含指定译法 \(contextual)/\(n)")
        let controls = Corpus.controls.map { lookup($0, d) }
        print("- 日常词对照组整词有释义 \(controls.filter { $0.full }.count)/\(controls.count)，含指定译法 \(controls.filter { $0.bilingual }.count)/\(controls.count)")
        check(!lookup(BilingualPair("qxvzzptr", "咔兹呒叽"), d).full, "无意义词未命中")
    }

    private func glossary(_ d: Direction) async throws {
        print("\n## 自定义术语与缓存 · \(d.rawValue)\n")
        let control = makeEngine(), variant = makeEngine()
        let sample = Corpus.domain[0].context.source(d)
        control.terms = ""
        let marker = d == .enToZh ? "测试标记甲" : "TESTMARKER"
        variant.terms = d == .enToZh ? "working electrode=\(marker)" : "\(marker)=工作电极"
        let parsed = parseTerms(variant.terms, direction: d)
        check(parsed == [Term(source: Corpus.domain[0].term.source(d), target: marker)], "术语方向和测试标记解析正确")
        let a = try await translate(sample, d, using: control)
        let b = try await translate(sample, d, using: variant)
        print("- 原文为「\(sample)」，指定译法为「\(marker)」")
        print("- 空术语表得到「\(a)」，自定义术语表得到「\(b)」")
        print("- 标记\(b.contains(marker) ? "出现" : "未出现")。两组使用独立引擎，均调用 Apple")
        let count = appleCalls
        let repeated = try await variant.translate(sample, direction: d)
        check(repeated.text == b && repeated.provider.contains("缓存") && appleCalls == count, "同请求再次翻译命中缓存")
    }

    // Feasibility only. Test an advisory term list without rewriting Apple's output.
    private func suggestions(_ d: Direction) async throws {
        print("\n## 本地术语提示实验 · \(d.rawValue)\n")
        let glossary = parseTerms(engine.terms, direction: d)
        let opposite: Direction = d == .enToZh ? .zhToEn : .enToZh
        let lines = [
            BilingualPair("Connect the working electrode to the reference electrode.",
                          "将工作电极与参比电极相连。"),
            BilingualPair("Measure the impedance of the counter electrode.",
                          "测量对电极的阻抗。"),
            BilingualPair("Clean the electrode before use.", "请在使用前对电极进行清洗。")
        ]
        print("仅在评测中使用应用默认术语表按原文匹配，英文忽略大小写且要求单词边界，中文按子串匹配。第三句是歧义对照。")
        print("\n| 原文 | Apple 原始译文 | 独立提示候选 |\n|---|---|---|")
        for pair in lines {
            let input = pair.source(d)
            let hits = glossary.filter { containsTerm(input, $0.source, opposite) }
            let translation = try await translate(input, d)
            let candidates = hits.map { "\($0.source) → \($0.target)" }.joined(separator: "、")
            print("| \(input) | \(cell(translation)) | \(candidates.isEmpty ? "无" : candidates) |")
        }
    }

    private func recognize(_ source: String) async throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try OCRFixture.draw(source, at: url)
        return try await TextCapture.recognizeImage(at: url)
    }

    private func mixedOCR() async throws {
        print("\n## Vision 中英混排\n")
        let input = "在25摄氏度下检查工作电极。 Check voltage."
        let result = try await recognize(input)
        check(input.filter { !$0.isWhitespace } == result.filter { !$0.isWhitespace },
              "忽略空白核对混排「\(input)」与「\(cell(result))」")
    }

    private func ocr(_ d: Direction) async throws {
        let pair = BilingualPair("Check the working electrode at 25 °C.", "在25摄氏度下检查工作电极。")
        let source = pair.source(d)
        let recognized = try await recognize(source)
        let translation = try await translate(recognized, d)
        print("\n## Vision 印刷体图片 · \(d.rawValue)\n")
        print("- 合成原文「\(source)」")
        print("- OCR「\(cell(recognized))」")
        print("- 译文「\(cell(translation))」")
        let normalized = { (s: String) in s.filter { !$0.isWhitespace } }
        check(normalized(source) == normalized(recognized), "忽略空白后 OCR 一致")
        check(translation.contains("25") && containsTerm(translation, Corpus.domain[0].term.target(d), d), "数字和工作电极译法保留")
    }

    private func longText(_ d: Direction, bytes: Int) async throws {
        var input = "", ids = [String]()
        let last = d == .enToZh ? "Final test 9851." : "最终测试9851。"
        while true {
            let id = String(7100 + ids.count)
            let line = d == .enToZh
                ? "Sample \(id) was measured in the laboratory after the last test.\n"
                : "上一次测试结束后，在实验室测量了编号为\(id)的样品。\n"
            guard input.utf8.count + line.utf8.count <= bytes - last.utf8.count else { break }
            ids.append(id)
            input += line
        }
        input += String(repeating: " ", count: bytes - input.utf8.count - last.utf8.count) + last
        ids.append("9851")
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try await translate(input, d)
        let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        // Swift also classifies 一 in 最后一次 as a number. Our IDs use ASCII digits.
        let numbers = result.split { !$0.isASCII || !$0.isNumber }.map(String.init)
        check(numbers == ids, "\(input.utf8.count) 字节 · \(ids.count) 个编号含尾标，实际 \(numbers.count) 个，核对顺序和内容，用时 \(elapsed) ms")
        print("  - 末句「\(last)」所在译文末尾「\(cell(String(result.suffix(45))))」")
    }

    private func fallback() async throws {
        print("\n## 离线回退\n")
        for (credential, reason) in [("", "尚未保存 API Key"), ("test-only", "达到每日估算预算")] {
            // These settings exist only inside the isolated test instance.
            let isolated = makeEngine(credential: credential)
            isolated.cloudEnabled = true
            isolated.dailyLimit = 0
            let before = appleCalls
            let result = try await isolated.translate("The battery is fully charged.", direction: .enToZh)
            check(appleCalls == before + 1 && result.provider.hasPrefix("Apple 离线") &&
                  result.provider.contains(reason) && isolated.usage == Usage() && result.text.contains("电池"),
                  "\(reason)时回退到 Apple，译文为「\(result.text)」")
        }
    }

    private func limits(_ d: Direction) async throws {
        for source in [" \t\n", String(repeating: "文", count: 8000) + "a"] {
            let before = appleCalls
            do {
                _ = try await engine.translate(source, direction: d)
                check(false, "应拒绝无效输入")
            } catch {
                check(appleCalls == before && error.localizedDescription.contains("24 KB"),
                      "拦截\(source.count < 4 ? "纯空白" : "24,001 字节")输入，不调用 Apple")
            }
        }
    }

    private func section(_ title: String, _ action: () async throws -> Void) async {
        do { try await action() }
        catch { check(false, "\(title)未完成 · \(cell(error.localizedDescription))") }
    }

    private func run() async {
        print("# Apple 原始离线翻译与查词基线（关闭专业术语）\n")
        print("使用内存偏好和已安装的中英语言包。测试材料均为合成文本或图片。")
        print("词典只统计系统识别整词范围且有释义的结果。△ 表示未检出指定译法，同义词、连字符和语境需要人工判断。↵ 表示换行。")
        for d in Direction.allCases {
            await section("日常") { try await daily(d) }
            await section("专业词") { try await terms(d) }
            await section("术语对照") { try await glossary(d) }
            await section("术语提示实验") { try await suggestions(d) }
            await section("识别翻译") { try await ocr(d) }
            print("\n## 长文本与边界 · \(d.rawValue)\n")
            for bytes in [1200, 4800, 12000, 24000] {
                await section("长文 \(bytes) 字节") { try await longText(d, bytes: bytes) }
            }
            await section("输入边界") { try await limits(d) }
        }
        await section("混排识别") { try await mixedOCR() }
        await section("回退") { try await fallback() }
        print("\n## 执行统计\n")
        let expected = (Corpus.general.count + Corpus.domain.count * 2) * Direction.allCases.count
        check(latencies.count == expected, "短文本无应用缓存返回 \(latencies.count)/\(expected)")
        if let first = latencies.first, latencies.count > 1 {
            let sorted = latencies.dropFirst().sorted()
            let p50 = sorted[(sorted.count - 1) / 2]
            let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
            print("- 首个短文本 \(Int(first.rounded())) ms，余下 \(sorted.count) 例 P50 \(Int(p50.rounded())) ms，P95 \(Int(p95.rounded())) ms。计入引擎和语言资源检查")
        }
        check(transportCalls == 0 && engine.usage == Usage(), "云传输尝试 \(transportCalls) 次，本次测试引擎的云用量为零")
        print("- Apple 调用 \(appleCalls) 次，运行检查失败 \(failures) 项。指定译法的命中数单列，不用于判定整体译文质量")
    }

    static func main() async {
        setbuf(stdout, nil)
        let evaluation = OfflineEvaluation()
        await evaluation.run()
        if evaluation.failures > 0 { exit(1) }
    }
}
