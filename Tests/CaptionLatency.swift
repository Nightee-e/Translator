import AVFoundation
import Combine
import Foundation
import Speech

// Render system voices only to temporary AIFF fixtures. Never call speak(),
// play(), start() on AudioController, or a device capture API.
private struct Clip {
    let text: String
    let expected: String
    let format: AVAudioFormat
    let samples: [Float]
    let frames: Int
    let beginning: Int
    let ending: Int

    init(_ text: String, _ expected: String, _ voice: String) throws {
        self.text = text
        self.expected = expected
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        writer.arguments = ["-o", file.path, "-v", voice, "-r", "165", text]
        try writer.run()
        writer.waitUntilExit()
        guard writer.terminationStatus == 0 else { throw CoreError.message("无法生成本机语音样本") }
        let audio = try AVAudioFile(forReading: file)
        format = audio.processingFormat
        guard format.channelCount == 1, audio.length > 0, audio.length < 10 * Int64(format.sampleRate),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.length)) else {
            throw CoreError.message("无效语音格式")
        }
        try audio.read(into: b)
        guard let data = b.floatChannelData?[0] else { throw CoreError.message("缺少浮点样本") }
        samples = Array(UnsafeBufferPointer(start: data, count: Int(b.frameLength)))
        frames = Int(format.sampleRate / 50)
        guard frames * 50 == Int(format.sampleRate),
              let first = samples.firstIndex(where: { abs($0) > 0.01 }),
              let last = samples.lastIndex(where: { abs($0) > 0.01 }) else { throw CoreError.message("未检测到语音") }
        beginning = first / frames
        ending = last / frames
    }

    func feed(_ tick: Int, to input: SpeechInput) throws {
        let size = AVAudioFrameCount(frames)
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size),
              let p = b.floatChannelData?[0] else { throw CoreError.message("创建音频块失败") }
        b.frameLength = size
        let from = tick * frames
        for i in 0..<frames { p[i] = from + i < samples.count ? samples[from + i] : 0 }
        input.send(b)
    }
}

private func now() -> Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

@main @MainActor private final class CaptionLatency {
    private let directions = Direction.allCases
    private var drafts: [Direction: Int] = [:]
    private var finalized: [UUID: Int] = [:]
    private var translated: [UUID: Int] = [:]
    private var failures = 0
    private var cloud = 0
    private var durations = [Int]()
    private var termHits = 0
    private var worstLag = 0
    private var errors = [String]()

    private func run() async throws {
        let pairs = try [
            [Clip("Please check the reference electrode.", "参比电极", "Samantha"),
             Clip("请检查工作电极。", "working electrode", "Tingting")],
            [Clip("Do not close the window.", "不要|别|勿&关&窗", "Samantha"),
             Clip("请不要关闭窗口。", "not|don't|don’t&close|shut&window", "Tingting")],
            [Clip("Keep the current density constant.", "电流密度&保持|维持", "Samantha"),
             Clip("请记录电流密度。", "current density&record|log", "Tingting")],
            [Clip("Please save a copy of the file.", "文件", "Samantha"),
             Clip("请保存一份文件。", "file", "Tingting")],
            [Clip("We found a memory leak.", "内存泄漏", "Samantha"),
             Clip("这个程序有内存泄漏。", "memory leak", "Tingting")],
            [Clip("Please measure the voltage.", "电压", "Samantha"),
             Clip("请测量电压。", "voltage", "Tingting")]
        ]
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
        defer { subscriber.cancel() }
        var lanes = [SpeechLane](), inputs = [SpeechInput]()
        let gap = CommandLine.arguments.contains("--short-gap") ? 75 : 165
        let boot = now()
        print("# 静默双向字幕实测\n")
        print("两路每组语音结束后补充 \(gap * 20) ms 静音，再送入下一组。")
        print("系统合成语音以 20 ms 音频块按实际时间同时送入两路识别器。以首末振幅超过 0.01 的块标记语音起止。首稿从起点计，定稿和译文从末块计，单位均为毫秒。未接入麦克风、系统采集或扬声器。")
        do {
            for d in directions {
                let lane = SpeechLane()
                lanes.append(lane)
                let sink = controller.captionSink(for: d)
                let input = try await lane.prepare(direction: d, hints: engine.speechHints(for: d), allowDownload: false, onResult: { text, final, end in
                    if !final && !text.isEmpty && self.drafts[d] == nil { self.drafts[d] = now() }
                    sink(text, final, end)
                }, onError: { self.errors.append($0) })
                inputs.append(input)
                print("- \(d.rawValue) 使用 \(lane.recognizerName)")
            }
            print("\n双路准备耗时 \(now() - boot) ms。以下各行保留原始识别和最终译文。\n")
            print("| 合成输入 | 识别定稿 | 译文 | 首稿 | 定稿 | 译文 | 定稿到译文 | 匹配 |")
            print("|---|---|---|---:|---:|---:|---:|---|")
            for pair in pairs {
                let count = controller.lines.count
                drafts.removeAll()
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
                        try clip.feed(i, to: inputs[index])
                    }
                }
                for (i, d) in directions.enumerated() {
                    let lines = controller.lines.dropFirst(count).filter { $0.direction == d }
                    guard lines.count == 1, let line = lines.first, let final = finalized[line.id],
                          let done = translated[line.id], !line.provider.isEmpty, done >= ends[i] else {
                        failures += 1
                        print("| \(pair[i].text) | \(lines.map(\.source).joined(separator: " / ")) | 分段或超时，无法单句计时 | — | — | — | — | 失败 |")
                        continue
                    }
                    let draft = drafts[d].map { String($0 - starts[i]) } ?? "—"
                    durations.append(done - ends[i])
                    let hit = pair[i].expected.components(separatedBy: "&").allSatisfy { alternatives in
                        alternatives.components(separatedBy: "|").contains { line.translated.localizedCaseInsensitiveContains($0) }
                    }
                    if hit { termHits += 1 }
                    let correction = line.provider.contains("同音校对") ? "（同音校对）" : ""
                    print("| \(pair[i].text) | \(line.source) | \(line.translated)\(correction) | \(draft) | \(final - ends[i]) | \(done - ends[i]) | \(done - final) | \(hit ? "是" : "请复核") |")
                }
            }
        } catch {
            for lane in lanes { await lane.stop() }
            throw error
        }
        let losses = inputs.map(\.dropCount).reduce(0, +)
        for lane in lanes { await lane.stop() }
        let times = durations.sorted()
        if !times.isEmpty {
            let middle = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
            print("\n- 语音结束至译文出现，中位数 \(middle) ms，P95 \(times[Int(ceil(Double(times.count) * 0.95)) - 1]) ms")
        }
        print("- 可测译文 \(times.count)/\(pairs.count * 2)，指定片段匹配 \(termHits)/\(pairs.count * 2)")
        print("- 丢块 \(losses)，最大送入调度偏差 \(worstLag) ms，云请求 \(cloud)，识别错误 \(errors.count)")
        for error in errors { print("- \(error)") }
        guard losses == 0, cloud == 0, errors.isEmpty, failures == 0,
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
