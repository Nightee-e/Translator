import AVFoundation
import Combine
import Foundation

/// A reproducible room simulation. Synthetic voices only. No audio device is opened.
private struct Lecture {
    let clips: [SpeechClip]
    let active: [Range<Int>]
    let samples: [Float]
    let frames: Int

    init(continuous: Bool) throws {
        let clips = try [
            SpeechClip("Please open the window.", "打开|开&窗", "Samantha"),
            SpeechClip("请检查 reference electrode 的电压。", "reference electrode&voltage", "Tingting"),
            SpeechClip(["We should meet in", "北京", "tomorrow morning."], "北京&明天", false),
            SpeechClip("请记录电流密度。", "current density", "Tingting"),
            SpeechClip(["Please check the", "工作电极", "before the test."], "工作电极&测试|试验", false),
            SpeechClip("这个 API 有 memory leak。", "API&memory leak", "Tingting"),
            SpeechClip("Please save a copy of the file.", "文件&存|保存", "Samantha"),
            SpeechClip(["请把这个", "report", "放在桌面上。"], "desktop&report", true),
            SpeechClip(["Can you explain", "内存泄漏", "in English?"], "内存泄漏|内存泄露&英语|英文", false),
            SpeechClip("明天下午三点开会。", "tomorrow&meeting|meet", "Tingting")
        ]
        let frames = clips[0].frames
        let rate = frames * 50
        guard clips.allSatisfy({ $0.frames == frames }) else { throw CoreError.message("语音采样率不一致") }
        var clean = [Float](repeating: 0, count: rate)
        var windows = [Range<Int>]()
        for (i, clip) in clips.enumerated() {
            let first = clip.beginning * frames
            let last = min(clip.samples.count, (clip.ending + 1) * frames)
            let begin = clean.count / frames
            clean += clip.samples[first..<last]
            clean += [Float](repeating: 0, count: (frames - clean.count % frames) % frames)
            windows.append(begin..<(clean.count / frames))
            let gap = continuous ? 8 : [37, 43, 32, 40][i % 4]
            clean += [Float](repeating: 0, count: gap * frames)
        }
        clean += [Float](repeating: 0, count: rate * 4)
        var seed: UInt64 = 100
        var noisy = [Float](repeating: 0, count: clean.count)
        for i in clean.indices {
            let phase = 2 * Double.pi * Double(i) / Double(rate)
            seed = 6_364_136_223_846_793_005 &* seed &+ 1
            let fan = (Double(seed >> 32) / 2147483648 - 1) * 0.004
            let room = 0.006 * sin(phase * 60) + 0.002 * sin(phase * 120) + fan
            var speech = clean[i]
            for (delay, gain) in [(47, Float(0.26)), (103, 0.15), (171, 0.09)] {
                let j = i - rate * delay / 1000
                if j >= 0 { speech += clean[j] * gain }
            }
            noisy[i] = speech * 0.24 + Float(room)
        }
        self.clips = clips
        self.frames = frames
        samples = noisy
        active = windows
    }

    func buffer(_ tick: Int) throws -> AVAudioPCMBuffer {
        let buffer = try clips[0].buffer(0)
        guard let dst = buffer.floatChannelData?[0] else { throw CoreError.message("缺少 PCM 数据") }
        samples.withUnsafeBufferPointer { src in dst.update(from: src.baseAddress! + tick * frames, count: frames) }
        return buffer
    }
}

// Chinese characters + English words. Ignore case, punctuation, and whitespace.
private func tokens(_ text: String) -> [String] {
    let s = text.lowercased()
    let expression = try! NSRegularExpression(pattern: #"\p{sc=Han}|[a-z]+|[0-9]+"#)
    return expression.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
        Range($0.range, in: s).map { String(s[$0]) }
    }
}

private func editCount(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for (i, x) in a.enumerated() {
        var next = [i + 1]
        for (j, y) in b.enumerated() {
            next.append(min(row[j] + (x == y ? 0 : 1), row[j+1] + 1, next[j] + 1))
        }
        row = next
    }
    return row[b.count]
}

@main @MainActor private final class LectureCheck {
    private var cloud = 0, errors = 0
    private var arrivals: [UUID:Int] = [:]
    private var previews = [Int]()
    private var start = 0
    private var now: Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
    private func run() async throws {
        guard CommandLine.arguments.dropFirst().allSatisfy({ ["--standard", "--continuous"].contains($0) }) else {
            throw CoreError.message("可用参数为 --standard 和 --continuous")
        }
        let standard = CommandLine.arguments.contains("--standard")
        let continuous = CommandLine.arguments.contains("--continuous")
        let lecture = try Lecture(continuous: continuous)
        let engine = Engine(defaults: MemoryPreferences(), readCredential: { "" }, writeCredential: { _ in },
                            transport: { _ in self.cloud += 1; throw CancellationError() }, offline: Engine.translateLocal)
        let controller = AudioController(engine: engine)
        let lane = CaptionLane()
        let result = controller.$lines.sink { [weak self] lines in
            guard let self else { return }
            for l in lines where !l.provider.isEmpty && !l.translated.isEmpty && self.arrivals[l.id] == nil {
                self.arrivals[l.id] = self.now - self.start
            }
        }
        let preview = controller.$micPreview.sink { [weak self] text in
            guard let self, !text.isEmpty else { return }
            self.previews.append(self.now - self.start)
        }
        defer { result.cancel(); preview.cancel() }
        let feed = try await lane.prepare(language: .automatic, engine: engine, allowDownload: false, adaptiveMic: !standard,
            onResult: controller.captionSink(for: .microphone), onError: { _ in self.errors += 1 })
        print("模式 \(standard ? "原始输入对照" : "麦克风自适应") · \(continuous ? "连续" : "短停顿") · \(lane.names)")
        start = now
        for tick in 0..<(lecture.samples.count / lecture.frames) {
            let delay = start + 20 * (tick + 1) - now
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            feed.send(try lecture.buffer(tick))
        }
        await lane.stop()
        let lines = controller.lines
        for line in lines {
            print("\(arrivals[line.id] ?? -1) ms · \(line.direction.rawValue) · \(line.source) → \(line.translated)")
        }
        let reference = tokens(lecture.clips.map(\.text).joined(separator: " "))
        let edits = editCount(reference, tokens(lines.map(\.source).joined(separator: " ")))
        var delays = [Int](), previewCount = 0
        for (i, clip) in lecture.clips.enumerated() {
            let interval = lecture.active[i]
            if previews.contains(where: { interval.contains($0 / 20) }) { previewCount += 1 }
            let end = interval.upperBound * 20
            let first = lines.first { line in
                guard let time = arrivals[line.id], time >= end else { return false }
                return clip.expected.components(separatedBy: "&").allSatisfy { group in
                    group.components(separatedBy: "|").contains { line.translated.localizedCaseInsensitiveContains($0) }
                }
            }
            if let id = first?.id, let time = arrivals[id] { delays.append(time - end) }
            else { print("未匹配 · \(clip.text)") }
        }
        delays.sort()
        let n = delays.count
        let median = n == 0 ? -1 : (delays[(n-1)/2] + delays[n/2])/2
        print("识别编辑数 \(edits)/\(reference.count) · 说话中有预览更新 \(previewCount)/\(lecture.clips.count) · 译文匹配 \(n)/\(lecture.clips.count) · 2 秒内 \(delays.filter { $0 <= 2000 }.count) · 匹配延迟中位数 \(median) ms")
        print("丢块 \(feed.dropped) · 错误 \(errors) · 云请求 \(cloud)")
        guard cloud == 0, errors == 0, feed.dropped == 0, !controller.running, !arrivals.isEmpty else { throw CoreError.message("运行异常") }
    }
    static func main() async {
        setbuf(stdout, nil)
        do { try await LectureCheck().run() }
        catch { print(error.localizedDescription); exit(1) }
    }
}
