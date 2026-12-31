import Foundation
import AVFoundation
import Combine

private func clockMS() -> Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

@MainActor private final class FixtureMicrophone: DictationInput {
    private(set) var send: ((AVAudioPCMBuffer) -> Void)?
    private(set) var starts = 0
    func start(useVoiceProcessing: Bool, onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
               onError: @escaping (String) -> Void) async throws {
        starts += 1
        send = onBuffer
    }
    func stop() { send = nil }
}

@main @MainActor private struct LiveInput {
    static func wait(_ label: String, _ ready: () -> Bool) async throws {
        let start = clockMS()
        while !ready() {
            if clockMS() - start > 12000 { throw CoreError.message("超时 · " + label) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func test() async throws {
        var attempts = 0
        let prefs = MemoryPreferences()
        prefs.set(true, forKey: "cloud")
        let engine = Engine(defaults: prefs, readCredential: { "fixture" }, writeCredential: { _ in },
                            transport: { _ in attempts += 1; throw CoreError.message("禁止网络") },
                            offline: Engine.translateLocal)
        let model = Model(engine: engine)
        var updates: [(Int, String)] = []
        let observer = model.$output.sink { value in
            if !value.isEmpty { updates.append((clockMS(), value)) }
        }
        defer { observer.cancel() }
        print("# 键入与语音输入实测\n")
        print("在隔离偏好中模拟已配置云服务，禁用测试进程网络。使用真实本机翻译，语音样本按 20 ms 块送入听写流程，未连接麦克风或扬声器。\n")
        for (source, expected, interval) in [("Check the reference electrode.", "参比电极", 65),
                                             ("催化剂加速了析氧反应。", "oxygen evolution reaction", 110)] {
            model.input = ""
            if source.first == "催" { model.swapLanguages() }
            updates = []
            let start = clockMS()
            for c in source {
                if !model.input.isEmpty { try await Task.sleep(for: .milliseconds(interval)) }
                model.input.append(c)
            }
            let lastKey = clockMS()
            try await wait("等待键入预览") { !model.updating }
            print("- 键入「\(source)」→「\(model.output)」")
            guard let first = updates.first, let last = updates.last, first.0 < lastKey,
                  model.output.localizedCaseInsensitiveContains(expected), model.provider.contains("预览"),
                  !model.busy else { throw CoreError.message("连续键入预览未通过 · \(model.status)") }
            print("  - 每字符 \(interval) ms，首次预览 \(first.0 - start) ms，最后一键到完整译文 \(last.0 - lastKey) ms，期间出现 \(updates.count) 次译文")
        }
        for (source, target, voice) in [("请记录电流密度。", "current density", "Tingting"),
                                         ("Please check the reference electrode.", "参比电极", "Samantha")] {
            model.input = ""
            if voice == "Samantha" { model.swapLanguages() }
            let clip = try SpeechClip(source, target, voice)
            let mic = FixtureMicrophone()
            updates = []
            model.startDictation(using: mic, allowDownload: false)
            try await wait("等待识别器启动") { model.dictationState != .preparing }
            guard model.dictationState == .listening else { throw CoreError.message("听写启动失败 · \(model.status)") }
            let start = clockMS()
            var onset = start
            var sawPartial = false
            for i in 0..<(clip.samples.count / clip.frames + 9) {
                let delay = start + (i + 1) * 20 - clockMS()
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                if i == clip.beginning { onset = clockMS() }
                mic.send?(try clip.buffer(i))
                if model.speechDraft != nil && !model.output.isEmpty { sawPartial = true }
            }
            let stop = clockMS()
            model.finishDictation()
            guard mic.send == nil else { throw CoreError.message("停止时音频源仍在运行") }
            try await wait("等待语音定稿") { !model.dictating && !model.updating }
            print("- 语音「\(source)」→ 识别「\(model.input)」→ 翻译「\(model.output)」")
            if !model.status.isEmpty { throw CoreError.message(model.status) }
            guard sawPartial, let first = updates.first, !model.input.isEmpty, model.speechDraft == nil,
                  model.output.localizedCaseInsensitiveContains(target) else { throw CoreError.message("听写或末句确认失败") }
            print("  - 首个译文 \(first.0 - onset) ms，点击停止到定稿译文 \(clockMS() - stop) ms")
        }
        let cancelled = FixtureMicrophone()
        let previous = model.input
        model.startDictation(using: cancelled, allowDownload: false)
        model.tab = .browser
        try await Task.sleep(for: .milliseconds(300))
        guard !model.dictating, cancelled.starts == 0, model.input == previous else {
            throw CoreError.message("切换页面未能取消语音输入或丢失已有文本")
        }
        print("- 准备时切换页面，未启动音频源，原文保留。")
        guard attempts == 0, engine.usage == Usage() else { throw CoreError.message("出现云传输或费用") }
        print("\n键入与听写测试通过，云传输尝试 \(attempts) 次。")
    }

    static func main() async {
        setbuf(stdout, nil)
        do { try await test() }
        catch { print("失败 · \(error.localizedDescription)"); exit(1) }
    }
}
