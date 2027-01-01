import AVFoundation
import Combine
import Foundation

// File-only input. Language and text labels are deliberately unavailable to
// the streaming recognizers. The scorer reads those after the run.
private struct Example: Decodable { let key: String }
private struct Reference: Decodable { let key, lang, ref: String }
private struct Clip {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    let key: String
    let samples: [Float]
    let first, last: Int
    var count: Int { (samples.count + 319) / 320 }

    init(_ example: Example) throws {
        key = example.key
        guard key.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw CoreError.message("无效样本编号")
        }
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: key + ".wav"))
        guard audio.processingFormat == Self.format, audio.length > 0, audio.length < 16000 * 120,
              let b = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(audio.length)) else {
            throw CoreError.message("需要 16 kHz 单声道录音")
        }
        try audio.read(into: b)
        let values = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
        // Relative threshold only locates the speech window. Keep the original gain.
        let threshold = (values.map { abs($0) }.max() ?? 0) * 0.05
        guard let a = values.firstIndex(where: { abs($0) > threshold }),
              let z = values.lastIndex(where: { abs($0) > threshold }) else { throw CoreError.message("没有检测到信号") }
        samples = values
        first = a / 320
        last = z / 320
    }

    func block(_ i: Int) throws -> AVAudioPCMBuffer {
        guard let b = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: 320) else {
            throw CoreError.message("无法分配音频块")
        }
        b.frameLength = 320
        let dst = b.floatChannelData![0]
        for j in 0..<320 { let k = i * 320 + j; dst[j] = k < samples.count ? samples[k] : 0 }
        return b
    }
}

@main @MainActor private final class Corpus {
    private var start = 0, cloud = 0, errors = 0, worst = 0
    private var seen = Set<UUID>()
    private var ends = [CaptionSource: Int]()
    private var clock: Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    private func log(_ event: [String: Any]) {
        var record = event
        record["ms"] = clock - start
        print(String(decoding: try! JSONSerialization.data(withJSONObject: record), as: UTF8.self))
    }

    private func run() async throws {
        let json = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        if CommandLine.arguments.dropFirst(2).first == "--text" {
            // A separate run prevents the control from priming the streaming cache.
            let items = try JSONDecoder().decode([[Reference]].self, from: json)
            let referenceEngine = Engine(defaults: MemoryPreferences(), readCredential: { "" },
                writeCredential: { _ in }, transport: { _ in throw CancellationError() }, offline: Engine.translateLocal)
            for item in items.joined() where ["en", "zh"].contains(item.lang) {
                let value = try await referenceEngine.translate(item.ref, direction: item.lang == "zh" ? .zhToEn : .enToZh, spoken: true)
                print(String(decoding: try JSONSerialization.data(withJSONObject: ["key": item.key, "out": value.text]), as: UTF8.self))
            }
            return
        }
        let pairs = try JSONDecoder().decode([[Example]].self, from: json).map { try $0.map(Clip.init) }
        guard !pairs.isEmpty, pairs.allSatisfy({ $0.count == 2 }) else { throw CoreError.message("需要双路样本") }
        let engine = Engine(defaults: MemoryPreferences(), readCredential: { "" }, writeCredential: { _ in },
                            transport: { _ in self.cloud += 1; throw CancellationError() }, offline: Engine.translateLocal)
        let controller = AudioController(engine: engine)
        let result = controller.$lines.sink { [weak self] lines in
            guard let self else { return }
            for l in lines where !l.translated.isEmpty && self.seen.insert(l.id).inserted {
                self.log(["event":"translation", "id":l.id.uuidString, "out":l.translated, "ok":!l.provider.isEmpty])
            }
        }
        let preview = controller.$systemPreview.map { (CaptionSource.system, $0) }
            .merge(with: controller.$micPreview.map { (CaptionSource.microphone, $0) })
            .sink { [weak self] d, text in
                guard let self, !text.isEmpty, let end = self.ends[d] else { return }
                self.log(["event":"preview", "lane":d.rawValue, "end":end])
            }
        defer { result.cancel(); preview.cancel() }
        var lanes = [CaptionLane](), inputs = [CaptionFeed]()
        let sources = [CaptionSource.system, .microphone]
        let boot = clock
        for d in sources {
            let lane = CaptionLane()
            lanes.append(lane)
            let sink = controller.captionSink(for: d)
            let feed = try await lane.prepare(language: .automatic, engine: engine, allowDownload: false,
                adaptiveMic: d == .microphone, onResult: { text, final, end, direction, confidence in
                    let id = controller.lines.last?.id
                    if end.isFinite { self.ends[d] = Int((end * 1000).rounded()) }
                    sink(text, final, end, direction, confidence)
                    if final, let line = controller.lines.last, line.id != id {
                        self.log(["event":"final", "lane":d.rawValue, "id":line.id.uuidString,
                                  "end":self.ends[d] ?? -1, "text":line.source, "uncertain":line.uncertain,
                                  "lang":line.direction == .enToZh ? "en" : "zh"])
                    }
                }, onError: { _ in self.errors += 1 })
            inputs.append(feed)
        }
        start = clock
        log(["event":"ready","boot":start-boot,"models":lanes.map(\.names)])
        var tick = 0
        for pair in pairs {
            let blocks = pair.map(\.count).max()! + 125
            for (i, clip) in pair.enumerated() {
                log(["event":"clip", "lane":sources[i].rawValue, "key":clip.key, "base":tick * 20,
                     "start":(tick+clip.first)*20, "finish":(tick+clip.last+1)*20, "limit":(tick+blocks)*20])
            }
            for i in 0..<blocks {
                tick += 1
                let due = start + tick * 20
                let remaining = due - clock
                if remaining > 0 { try await Task.sleep(for: .milliseconds(remaining)) }
                worst = max(worst, clock - due)
                for (k, clip) in pair.enumerated() { inputs[k].send(try clip.block(i)) }
            }
        }
        let reviews = lanes.compactMap(\.review)
        let checks = reviews.reduce(0) { $0 + $1.checks }
        let changes = reviews.reduce(0) { $0 + $1.revisions }
        let timeouts = reviews.reduce(0) { $0 + $1.expired }
        for lane in lanes { await lane.stop() }
        try await Task.sleep(for: .seconds(1))
        let lost = inputs.reduce(0) { $0 + $1.dropped }
        log(["event":"done", "lost":lost, "cloud":cloud, "errors":errors, "worst":worst,
             "reviews":checks, "changes":changes, "timeouts":timeouts])
        guard errors == 0, cloud == 0, lost == 0, !controller.running else { throw CoreError.message("测试异常") }
    }

    static func main() async {
        setbuf(stdout, nil)
        do { try await Corpus().run() }
        catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
    }
}
