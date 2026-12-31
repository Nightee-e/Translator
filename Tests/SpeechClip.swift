import AVFoundation
import Foundation

// Render system voices only to temporary AIFF fixtures. Never call speak(),
// play(), start() on AudioController, or a device capture API.
struct SpeechClip {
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

    func buffer(_ tick: Int) throws -> AVAudioPCMBuffer {
        let size = AVAudioFrameCount(frames)
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size),
              let p = b.floatChannelData?[0] else { throw CoreError.message("创建音频块失败") }
        b.frameLength = size
        let from = tick * frames
        for i in 0..<frames { p[i] = from + i < samples.count ? samples[from + i] : 0 }
        return b
    }
}

extension SpeechClip {
    // Join two monolingual system voices with a short in-sentence gap.
    init(_ parts: [String], _ expected: String, _ chineseFirst: Bool) throws {
        let segments = try parts.enumerated().map { i, part in
            try SpeechClip(part, "", (i.isMultiple(of: 2) == chineseFirst) ? "Tingting" : "Samantha")
        }
        guard let head = segments.first, segments.allSatisfy({ $0.format == head.format }) else {
            throw CoreError.message("合成片段格式不匹配")
        }
        var joined = [Float]()
        for clip in segments {
            let start = max(0, (clip.beginning - 2) * clip.frames)
            let end = min(clip.samples.count, (clip.ending + 3) * clip.frames)
            joined.append(contentsOf: clip.samples[start..<end])
        }
        self.text = parts.joined(separator: " ")
        self.expected = expected
        format = head.format
        samples = joined
        frames = head.frames
        beginning = joined.firstIndex(where: { abs($0) > 0.01 })! / head.frames
        ending = joined.lastIndex(where: { abs($0) > 0.01 })! / head.frames
    }
}
