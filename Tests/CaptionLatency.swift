import AVFoundation
import Combine
import Foundation
import Speech

private func now() -> Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

@main @MainActor private final class CaptionLatency {
    private let sources = CaptionSource.allCases
    private var drafts: [CaptionSource: Int] = [:]
    private var firstPreview: [CaptionSource: Int] = [:]
    private var previewDirections: [CaptionSource: Direction] = [:]
    private var previewTimes: [Int] = []
    private var beforeEnd = 0
    private var finalized: [UUID: Int] = [:]
    private var translated: [UUID: Int] = [:]
    private var failures = 0
    private var cloud = 0
    private var durations = [Int]()
    private var termHits = 0
    private var worstLag = 0
    private var errors = [String]()

    private func run() async throws {
        let mixed = CommandLine.arguments.contains("--mixed")
        let clips = try mixed ? [
            [SpeechClip(["Please measure the", "电压", "before we start."], "测量&电压&开始", false),
             SpeechClip("请检查 reference electrode 的电压。", "check&reference electrode&voltage", "Tingting")],
            [SpeechClip(["We should meet in", "北京", "tomorrow morning."], "北京&明天&见|会", false),
             SpeechClip("这个 API 有 memory leak。", "API&memory leak", "Tingting")],
            [SpeechClip(["Can you explain", "电流密度", "in English?"], "解释&电流密度&英语|英文", false),
             SpeechClip(["请把这个", "file", "保存到桌面。"], "file&save&desktop", true)],
            [SpeechClip(["Please check the", "工作电极", "before the test."], "检查&工作电极&测试|试验", false),
             SpeechClip(["这个", "software", "运行得很快。"], "software&fast|quick", true)]
        ] : [
            [SpeechClip("Please check the reference electrode.", "参比电极", "Samantha"),
             SpeechClip("请检查工作电极。", "working electrode", "Tingting")],
            [SpeechClip("Do not close the window.", "不要|别|勿&关&窗", "Samantha"),
             SpeechClip("请不要关闭窗口。", "not|don't|don’t&close|shut&window", "Tingting")],
            [SpeechClip("Keep the current density constant.", "电流密度&保持|维持", "Samantha"),
             SpeechClip("请记录电流密度。", "current density&record|log", "Tingting")],
            [SpeechClip("Please save a copy of the file.", "文件", "Samantha"),
             SpeechClip("请保存一份文件。", "file", "Tingting")],
            [SpeechClip("We found a memory leak.", "内存泄漏", "Samantha"),
             SpeechClip("这个程序有内存泄漏。", "memory leak", "Tingting")],
            [SpeechClip("Please measure the voltage.", "电压", "Samantha"),
             SpeechClip("请测量电压。", "voltage", "Tingting")]
        ]
        let auto = mixed || CommandLine.arguments.contains("--auto")
        let reverse = CommandLine.arguments.contains("--reverse")
        let settings: [CaptionLanguage] = auto ? [.automatic, .automatic]
            : (reverse ? [.chinese, .english] : [.english, .chinese])
        // Switch languages mid-session, including simultaneous same-language speech.
        let order = mixed ? [[0,1],[1,0],[0,1],[1,0]] : auto ? [[0,1],[1,0],[1,1],[0,0],[0,1],[1,0]]
                         : Array(repeating: reverse ? [1,0] : [0,1], count: clips.count)
        let pairs = clips.enumerated().map { i, pair in order[i].map { pair[$0] } }
        let engine = Engine(defaults: MemoryPreferences(), readCredential: { "" }, writeCredential: { _ in },
                            transport: { _ in self.cloud += 1; throw CoreError.message("禁止云端请求") },
                            offline: Engine.translateLocal)
        let controller = AudioController(engine: engine)
        let subscriber = controller.$lines.sink { [weak self] items in
            guard let self else { return }
            for line in items {
                if self.finalized[line.id] == nil { self.finalized[line.id] = now() }
                if !line.translated.isEmpty, self.translated[line.id] == nil { self.translated[line.id] = now() }
            }
        }
        let previews = controller.$systemPreview.map { (CaptionSource.system, $0) }
            .merge(with: controller.$micPreview.map { (CaptionSource.microphone, $0) })
            .sink { [weak self] pair in
                guard let self, !pair.1.isEmpty, self.firstPreview[pair.0] == nil else { return }
                self.firstPreview[pair.0] = now()
                self.previewDirections[pair.0] = pair.0 == .system ? controller.systemDirection : controller.micDirection
            }
        defer { subscriber.cancel(); previews.cancel() }
        var lanes = [CaptionLane](), inputs = [CaptionFeed]()
        let gap = CommandLine.arguments.contains("--short-gap") ? 75 : 165
        let boot = now()
        print("# 静默双向字幕实测\n")
        print("两路每组语音结束后补充 \(gap * 20) ms 静音，再送入下一组。")
        print("系统合成语音以 20 ms 音频块按实际时间同时送入两路识别器。以首末振幅超过 0.01 的块标记语音起止。识别首稿和翻译首屏从起点计，定稿和最终译文从末块计，单位均为毫秒。未接入麦克风、系统采集或扬声器。")
        do {
            for (index, d) in sources.enumerated() {
                let lane = CaptionLane()
                lanes.append(lane)
                let sink = controller.captionSink(for: d)
                let input = try await lane.prepare(language: settings[index], engine: engine, allowDownload: false,
                    adaptiveMic: d == .microphone, onResult: { text, final, end, direction, confidence in
                    if !final && !text.isEmpty && self.drafts[d] == nil { self.drafts[d] = now() }
                    sink(text, final, end, direction, confidence)
                }, onError: { self.errors.append($0) })
                inputs.append(input)
                print("- \(d.rawValue) · \(settings[index].label) · \(lane.names.joined(separator: " + "))")
            }
            print("\n双路准备耗时 \(now() - boot) ms。以下各行保留原始识别和最终译文。\n")
            print("| 合成输入 | 识别定稿 | 译文 | 首稿 | 翻译首屏 | 定稿 | 最终译文 | 定稿到译文 | 匹配 |")
            print("|---|---|---|---:|---:|---:|---:|---:|---|")
            for (round, pair) in pairs.enumerated() {
                let count = controller.lines.count
                drafts.removeAll()
                firstPreview.removeAll()
                previewDirections.removeAll()
                let begin = now()
                var starts = [0, 0], ends = [0, 0]
                // Keep the same analyzers live between utterances. No test-side flush.
                let blocks = pair.map { $0.samples.count / $0.frames }.max()! + gap
                for i in 0..<blocks {
                    let remaining = begin + 20 * (i + 1) - now()
                    if remaining > 0 { try await Task.sleep(for: .milliseconds(remaining)) }
                    worstLag = max(worstLag, now() - begin - 20 * (i + 1))
                    for (index, clip) in pair.enumerated() {
                        if i == clip.beginning { starts[index] = now() }
                        if i == clip.ending { ends[index] = now() }
                        inputs[index].send(try clip.buffer(i))
                    }
                }
                for (i, d) in sources.enumerated() {
                    let lines = controller.lines.dropFirst(count).filter { $0.input == d }
                    guard lines.count == 1, let line = lines.first,
                          line.direction == (order[round][i] == 0 ? Direction.enToZh : .zhToEn),
                          let final = finalized[line.id],
                          let done = translated[line.id], !line.provider.isEmpty, done >= ends[i] else {
                        failures += 1
                        print("| \(d.rawValue) · \(pair[i].text) | \(lines.map(\.source).joined(separator: " / ")) | 分段或超时，无法单句计时 | — | — | — | — | — | 失败 |")
                        continue
                    }
                    if mixed && (line.source.range(of: #"\p{sc=Han}"#, options: .regularExpression) == nil ||
                                 line.source.range(of: "[A-Za-z]", options: .regularExpression) == nil) {
                        print("混合原文缺少中文或英文 · \(line.source)")
                        failures += 1
                    }
                    if previewDirections[d] != line.direction {
                        print("首屏方向不匹配 · \(d.rawValue) · \(pair[i].text)")
                        failures += 1
                    }
                    let draft = drafts[d].map { String($0 - starts[i]) } ?? "—"
                    var preview = "—"
                    if let first = firstPreview[d], first < final, first >= starts[i] {
                        previewTimes.append(first - starts[i])
                        preview = String(first - starts[i])
                        if first < ends[i] { beforeEnd += 1 }
                    }
                    durations.append(done - ends[i])
                    let hit = pair[i].expected.components(separatedBy: "&").allSatisfy { alternatives in
                        alternatives.components(separatedBy: "|").contains { line.translated.localizedCaseInsensitiveContains($0) }
                    }
                    if hit { termHits += 1 }
                    let correction = line.provider.contains("同音校对") ? "（同音校对）" : ""
                    print("| \(d.rawValue) · \(pair[i].text) | \(line.source) | \(line.translated)\(correction) | \(draft) | \(preview) | \(final - ends[i]) | \(done - ends[i]) | \(done - final) | \(hit ? "是" : "请复核") |")
                }
            }
        } catch {
            for lane in lanes { await lane.stop() }
            throw error
        }
        let losses = inputs.map(\.dropped).reduce(0, +)
        for lane in lanes { await lane.stop() }
        previewTimes.sort()
        if !previewTimes.isEmpty {
            let center = (previewTimes[(previewTimes.count - 1) / 2] + previewTimes[previewTimes.count / 2]) / 2
            print("\n- 定稿前的译文预览 \(previewTimes.count)/\(pairs.count * 2)，语音结束前已出现 \(beforeEnd) 句。开口到首次译文中位数 \(center) ms")
        }
        let times = durations.sorted()
        if !times.isEmpty {
            let middle = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
            print("\n- 语音结束至译文出现，中位数 \(middle) ms，P95 \(times[Int(ceil(Double(times.count) * 0.95)) - 1]) ms")
        }
        print("- 可测译文 \(times.count)/\(pairs.count * 2)，指定片段匹配 \(termHits)/\(pairs.count * 2)")
        print("- 丢块 \(losses)，最大送入调度偏差 \(worstLag) ms，云请求 \(cloud)，识别错误 \(errors.count)")
        for error in errors { print("- \(error)") }
        guard previewTimes.count == pairs.count * 2, beforeEnd > 0,
              controller.systemDraft.isEmpty, controller.micDraft.isEmpty,
              controller.systemPreview.isEmpty, controller.micPreview.isEmpty,
              losses == 0, cloud == 0, errors.isEmpty, failures == 0,
              controller.lines.count == pairs.count * 2, termHits == pairs.count * 2, !controller.running else {
            throw CoreError.message("实时字幕运行检查未通过")
        }
    }

    static func main() async {
        setbuf(stdout, nil)
        do { try await CaptionLatency().run() }
        catch { print("失败 · \(error.localizedDescription)"); exit(1) }
    }
}
