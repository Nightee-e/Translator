import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import Speech
import Combine

// SystemCapture's ScreenCaptureKit configuration and PCM extraction adapted from
// Audicap, Copyright (c) 2026 ShinoKana, MIT (ThirdPartyLicenses/audicap.txt).
// Upstream AudicapApp.swift blob 548d96481afc13ccd77b6de2955c50cb8ff8b483.
// Adaptations: explicit async lifetime, no recording, no background reconnect.
final class SystemCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.personal.translator.capture")
    private let onBuffer: (AVAudioPCMBuffer) -> Void
    private let onError: (String) -> Void
    private var stream: SCStream?
    init(onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onError: @escaping (String) -> Void) {
        self.onBuffer = onBuffer; self.onError = onError
    }
    @MainActor func start(bundleID: String) async throws {
        let content = try await SCShareableContent.current
        try Task.checkCancellation()
        guard let display = content.displays.first else { throw CoreError.message("找不到显示器") }
        let config = SCStreamConfiguration()
        config.capturesAudio = true; config.sampleRate = 16000; config.channelCount = 1
        config.excludesCurrentProcessAudio = true
        config.width = 64; config.height = 64
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        let filter: SCContentFilter
        if bundleID.isEmpty {
            filter = SCContentFilter(display: display, excludingWindows: [])
        } else {
            let chosen = content.applications.filter { $0.bundleIdentifier == bundleID }
            guard !chosen.isEmpty else { throw CoreError.message("选定应用已退出，请刷新音频来源") }
            filter = SCContentFilter(display: display, including: chosen, exceptingWindows: [])
        }
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        stream = s
        try await s.startCapture()
        if Task.isCancelled { try? await s.stopCapture(); stream = nil; throw CancellationError() }
    }
    @MainActor func stop() async { let s = stream; stream = nil; try? await s?.stopCapture() }
    func stream(_ stream: SCStream, didStopWithError error: Error) { onError("系统音频中断：\(error.localizedDescription)") }
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferDataIsReady(sb),
              let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd),
              let fmt = AVAudioFormat(streamDescription: asbd) else { return }
        let n = CMSampleBufferGetNumSamples(sb)
        guard n > 0, n <= Int(Int32.max),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n),
                 into: buf.mutableAudioBufferList) == noErr else { return }
        onBuffer(buf)
    }
}

@MainActor final class MicCapture {
    private let engine = AVAudioEngine()
    private var tapped = false
    private(set) var voiceProcessingUnavailable = false
    private var configurationObserver: NSObjectProtocol?
    func start(useVoiceProcessing: Bool, onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onError: @escaping (String) -> Void) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CoreError.message("请授权麦克风") }
        try Task.checkCancellation()
        let input = engine.inputNode
        if useVoiceProcessing {
            do { try input.setVoiceProcessingEnabled(true) }
            catch { voiceProcessingUnavailable = true }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CoreError.message("麦克风输入格式无效") }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in onBuffer(buffer) }
        tapped = true
        do { try engine.start() } catch { stop(); throw error }
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            onError("麦克风配置变化，请重新开始采集。")
        }
    }
    func stop() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver); self.configurationObserver = nil }
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        engine.stop()
    }
}

// Derived conversion pattern from Audicap Recognizer.swift, MIT, blob
// c95bfd3a7168d20abfe6f411400dc3c0b3217b82. Each instance is one fixed language;
// conversion state is locked, lifetime is explicit, no automatic language release.
final class SpeechInput: @unchecked Sendable {
    private let format: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private var position = CMTime.zero
    private var stopped = false
    private var muted = false
    private var dropped = 0
    private var signalProcessor: MicrophoneProcessor?
    private let reviewWindow: CaptionWindow?
    private var pause: SpeechPause
    private let onPause: ((CMTime) -> Void)?
    init(format: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
         pauseSeconds: Double = 0.75, adaptiveMic: Bool = false, bilingual: Bool = false,
         reviewWindow: CaptionWindow? = nil, onPause: ((CMTime) -> Void)? = nil) throws {
        self.reviewWindow = reviewWindow
        self.pause = SpeechPause(threshold: pauseSeconds)
        self.onPause = onPause
        // The current macOS 27 runtime traps when an unsupported Float32 PCM
        // format is passed directly to AnalyzerInput. Keep the supported speech
        // feed conservative; input devices themselves may still provide Float32.
        guard format.commonFormat == .pcmFormatInt16, format.channelCount == 1,
              format.sampleRate.isFinite, format.sampleRate > 0 else {
            throw CoreError.message("语音分析器需要兼容的 Int16 单声道音频格式")
        }
        self.format = format; self.continuation = continuation
        signalProcessor = adaptiveMic || bilingual ? MicrophoneProcessor(sampleRate: format.sampleRate, microphone: adaptiveMic) : nil
    }
    func send(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped, buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        let output: AVAudioPCMBuffer
        if buffer.format == format {
            guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return }
            copy.frameLength = buffer.frameLength
            let src = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for index in 0..<min(src.count, dst.count) {
                if let a = src[index].mData, let b = dst[index].mData {
                    memcpy(b, a, Int(min(src[index].mDataByteSize, dst[index].mDataByteSize)))
                }
            }
            output = copy
        } else {
            if converter == nil || sourceFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: format); sourceFormat = buffer.format
            }
            guard let converter,
                  let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)) + 256) else { return }
            var sent = false; var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if sent { status.pointee = .noDataNow; return nil }
                sent = true; status.pointee = .haveData; return buffer
            }
            guard error == nil, out.frameLength > 0 else { return }
            output = out
        }
        if muted {
            let channels = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
            for ch in channels { if let data = ch.mData { memset(data, 0, Int(ch.mDataByteSize)) } }
        }
        let at = position
        if let reviewWindow, let samples = output.int16ChannelData?[0] {
            reviewWindow.append(samples, count: Int(output.frameLength), rate: format.sampleRate, start: at.seconds)
        }
        var cut: Int?
        if !muted, signalProcessor != nil, let samples = output.int16ChannelData?[0] {
            cut = signalProcessor?.process(UnsafeMutableBufferPointer(start: samples, count: Int(output.frameLength)))
        }
        if let reviewWindow, let span = signalProcessor?.reviewSpan {
            reviewWindow.gap?(span.start, span.end)
        }
        position = CMTimeAdd(position, CMTime(seconds: Double(output.frameLength) / format.sampleRate, preferredTimescale: 48000))
        if case .dropped = continuation.yield(AnalyzerInput(buffer: output, bufferStartTime: at)) { dropped += 1 }
        if signalProcessor != nil {
            if let cut {
                let offset = CMTime(seconds: Double(cut) / format.sampleRate - 0.04, preferredTimescale: 48000)
                onPause?(CMTimeAdd(at, offset))
            }
        } else if let onPause, !muted, let samples = output.int16ChannelData?[0] {
            let range = UnsafeBufferPointer(start: samples, count: Int(output.frameLength))
            let active = range.contains { $0 > 64 || $0 < -64 }
            if pause.observe(active: active, seconds: Double(range.count) / format.sampleRate) {
                // Leave the freshest frames in the analyzer for the next phrase.
                onPause(CMTimeSubtract(position, CMTime(value: 12, timescale: 100)))
            }
        }
    }
    func setMuted(_ value: Bool) { lock.lock(); muted = value; lock.unlock() }
    func finish() { lock.lock(); stopped = true; continuation.finish(); lock.unlock() }
    var dropCount: Int { lock.lock(); defer { lock.unlock() }; return dropped }
}

// Request a final result only after sustained low-level audio. In noisy
// conditions rely on the recognizer's natural endpoints. Never submit drafts.
struct SpeechPause {
    let threshold: Double
    init(threshold: Double) { self.threshold = threshold }
    private var voice = 0.0
    private var quiet = 0.0
    mutating func observe(active: Bool, seconds: Double) -> Bool {
        if active {
            voice += seconds
            quiet = 0
            return false
        }
        quiet += seconds
        guard quiet >= threshold else { return false }
        let shouldFinalize = voice >= 0.15
        voice = 0
        return shouldFinalize
    }
}

// Use the on-device English dictation module when its assets are installed.
// Keep the progressive transcriber for Mandarin and as a fallback for English.
enum LocalRecognizer {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    static func select(_ direction: Direction, confidence: Bool = false, adaptiveMic: Bool = false) async -> LocalRecognizer? {
        let locale = Locale(identifier: direction.sourceLocale)
        if direction == .enToZh,
           let equivalent = await DictationTranscriber.supportedLocale(equivalentTo: locale),
           await DictationTranscriber.installedLocales.contains(equivalent) {
            return .dictation(DictationTranscriber(locale: equivalent, contentHints: adaptiveMic ? [.farField] : [],
                transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults, .frequentFinalization],
                attributeOptions: confidence ? [.audioTimeRange, .transcriptionConfidence] : [.audioTimeRange]))
        }
        guard SpeechTranscriber.isAvailable,
              let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        var preset = SpeechTranscriber.Preset.timeIndexedProgressiveTranscription
        if confidence { preset.attributeOptions.insert(.transcriptionConfidence) }
        return .speech(SpeechTranscriber(locale: equivalent, preset: preset))
    }

    var module: any SpeechModule {
        switch self {
        case .speech(let value): return value
        case .dictation(let value): return value
        }
    }

    var name: String {
        switch self {
        case .speech: return "SpeechTranscriber"
        case .dictation: return "DictationTranscriber"
        }
    }

    @MainActor func listen(_ send: (AttributedString, Bool, CMTimeRange) -> Void) async throws {
        switch self {
        case .speech(let value):
            for try await item in value.results {
                try Task.checkCancellation()
                send(item.text, item.isFinal, item.range)
            }
        case .dictation(let value):
            for try await item in value.results {
                try Task.checkCancellation()
                send(item.text, item.isFinal, item.range)
            }
        }
    }
}

@MainActor final class SpeechLane {
    static func cleanFinal(_ raw: String) -> String {
        guard raw.rangeOfCharacter(from: .alphanumerics) != nil else { return "" }
        // Strip orphan punctuation from a previous utterance, never a
        // leading decimal point, negative sign, unit, or opening quotation.
        return raw.replacingOccurrences(of: #"^[\s.,，。…!?！？、]+(?=\p{L})"#, with: "", options: .regularExpression)
    }

    private(set) var recognizerName = ""
    private var pendingDraft = false
    private var analyzer: SpeechAnalyzer?
    private var input: SpeechInput?
    private var results: Task<Void, Never>?
    func prepare(direction: Direction, hints: [String] = [], allowDownload: Bool = true,
                 onResult: @escaping (String, Bool, Double) -> Void, onError: @escaping (String) -> Void) async throws -> SpeechInput {
        try await prepareResults(direction: direction, hints: hints, allowDownload: allowDownload, confidence: false,
                                 onResult: { onResult($0.text, $0.final, $0.end) }, onError: onError)
    }

    func prepareResults(direction: Direction, hints: [String], allowDownload: Bool, confidence: Bool, adaptiveMic: Bool = false,
                        reviewWindow: CaptionWindow? = nil, onResult: @escaping (SpeechCandidate) -> Void,
                        onError: @escaping (String) -> Void) async throws -> SpeechInput {
        guard let recognizer = await LocalRecognizer.select(direction, confidence: confidence, adaptiveMic: adaptiveMic) else {
            throw CoreError.message("本机 SpeechAnalyzer 不支持 \(direction.sourceLocale)")
        }
        let module = recognizer.module
        recognizerName = recognizer.name
        if await AssetInventory.status(forModules: [module]) != .installed {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try Task.checkCancellation()
                guard allowDownload else { throw CoreError.message("离线评测需要已安装的本机语音资源") }
                try await request.downloadAndInstall()
            }
        }
        try Task.checkCancellation()
        guard let preferred = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw CoreError.message("语音分析格式不可用")
        }
        let format: AVAudioFormat
        if preferred.commonFormat == .pcmFormatInt16, preferred.channelCount == 1 {
            format = preferred
        } else {
            let compatible = await module.availableCompatibleAudioFormats
            guard let safe = compatible.first(where: { $0.commonFormat == .pcmFormatInt16 && $0.channelCount == 1 && $0.sampleRate > 0 }) else {
                throw CoreError.message("语音模块没有提供兼容的 Int16 单声道格式")
            }
            format = safe
        }
        try Task.checkCancellation()
        let a = SpeechAnalyzer(modules: [module])
        let (sequence, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(512))
        // The two automatic lanes must see the same acoustic boundaries.
        // Fixed-language dictation keeps its own trailing silence threshold.
        let feeder = try SpeechInput(format: format, continuation: continuation,
                                     pauseSeconds: direction == .enToZh ? 1.1 : 0.75, adaptiveMic: adaptiveMic, bilingual: confidence, reviewWindow: reviewWindow) { [weak self, weak a] boundary in
            Task { @MainActor in
                guard let self, let a, self.analyzer === a, adaptiveMic || confidence || self.pendingDraft else { return }
                try? await a.finalize(through: boundary)
            }
        }
        input = feeder; analyzer = a
        results = Task { @MainActor [weak self] in
            do {
                try await recognizer.listen { attributed, final, range in
                    guard let self else { return }
                    let raw = String(attributed.characters)
                    let text = final ? Self.cleanFinal(raw) : raw
                    if final { self.pendingDraft = false }
                    else if raw.rangeOfCharacter(from: .alphanumerics) != nil { self.pendingDraft = true }
                    var start = range.start.seconds
                    var end = CMTimeRangeGetEnd(range).seconds
                    var score: Double?
                    var tokens = [CaptionToken]()
                    if confidence && final {
                        tokens = attributed.runs.map { run in
                            CaptionToken(text: String(attributed[run.range].characters),
                                         start: run.audioTimeRange?.start.seconds ?? .nan,
                                         end: run.audioTimeRange.map { CMTimeRangeGetEnd($0).seconds } ?? .nan,
                                         confidence: run.transcriptionConfidence)
                        }
                        let scores = tokens.compactMap(\.confidence).filter(\.isFinite)
                        if !scores.isEmpty { score = scores.reduce(0, +) / Double(scores.count) }
                        if let first = tokens.first(where: { $0.start.isFinite }),
                           let last = tokens.last(where: { $0.end.isFinite }), last.end > first.start {
                            start = first.start
                            end = last.end
                        }
                    }
                    onResult(SpeechCandidate(direction: direction, text: text, final: final,
                                             start: start, end: end, confidence: score, tokens: tokens))
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { onError(error.localizedDescription) } }
        }
        do {
            if !hints.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings = [.general: hints]
                // Context support varies by speech module. Keep unhinted
                // transcription available if this system rejects the hints.
                try? await a.setContext(context)
                try Task.checkCancellation()
            }
            try await a.prepareToAnalyze(in: format)
            try Task.checkCancellation()
            try await a.start(inputSequence: sequence)
            try Task.checkCancellation()
        } catch { await stop(); throw error }
        return feeder
    }
    /// End a user-initiated dictation after the microphone has already stopped.
    func finishUtterance() async throws {
        input?.finish()
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
        await results?.value
    }

    func stop() async {
        pendingDraft = false
        input?.finish(); results?.cancel(); results = nil
        let a = analyzer; analyzer = nil; input = nil
        await a?.cancelAndFinishNow()
    }
    var dropped: Int { input?.dropCount ?? 0 }
}

struct CaptureApp: Identifiable, Hashable {
    let id: String
    let name: String
}
enum AudioMode: String, CaseIterable {
    case system = "系统音频"
    case microphone = "麦克风"
    case dual = "同时采集"
}
struct Caption: Identifiable {
    let id = UUID()
    let input: CaptionSource
    let source: String
    var translated = ""
    var provider = ""
    let direction: Direction
    let uncertain: Bool
    var directionLabel: String { direction.rawValue + (uncertain ? " · 识别存疑" : "") }
}
private final class PlaybackDelegate: NSObject, AVSpeechSynthesizerDelegate {
    let ended: () -> Void
    init(ended: @escaping () -> Void) { self.ended = ended }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended() }
}
@MainActor final class AudioController: ObservableObject {
    @Published var mode: AudioMode = .system
    @Published var systemLanguage: CaptionLanguage {
        didSet { preferences?.set(systemLanguage.rawValue, forKey: "captionSystemLanguage") }
    }
    @Published var micLanguage: CaptionLanguage {
        didSet { preferences?.set(micLanguage.rawValue, forKey: "captionMicLanguage") }
    }
    @Published private(set) var systemDirection: Direction?
    @Published private(set) var micDirection: Direction?
    @Published var speakSystemTranslations = false
    @Published var selectedApp = ""
    @Published private(set) var availableApps: [CaptureApp] = []
    @Published private(set) var refreshingApps = false
    @Published private(set) var running = false
    @Published private(set) var preparing = false
    @Published private(set) var stopping = false
    @Published private(set) var status = "未采集"
    @Published private(set) var systemDraft = ""
    @Published private(set) var micDraft = ""
    @Published private(set) var systemPreview = ""
    @Published private(set) var micPreview = ""
    private let systemWorker = LiveTranslation()
    private let micWorker = LiveTranslation()
    @Published private(set) var lines: [Caption] = []
    private var system: SystemCapture?
    private var mic: MicCapture?
    private var systemLane: CaptionLane?
    private var micLane: CaptionLane?
    private var startTask: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var pending: [UUID] = []
    private var systemGate = FinalSegmentGate()
    private var micGate = FinalSegmentGate()
    private let engine: Engine
    private let voice = AVSpeechSynthesizer()
    private var voiceDelegate: PlaybackDelegate?
    private var systemFeed: CaptionFeed?
    private var generation = UUID()
    private let preferences: TranslationPreferences?
    init(engine: Engine, preferences: TranslationPreferences? = nil) {
        self.preferences = preferences
        systemLanguage = CaptionLanguage(rawValue: preferences?.string(forKey: "captionSystemLanguage") ?? "") ?? .automatic
        micLanguage = CaptionLanguage(rawValue: preferences?.string(forKey: "captionMicLanguage") ?? "") ?? .automatic
        self.engine = engine
        let delegate = PlaybackDelegate { [weak self] in
            Task { @MainActor in self?.systemFeed?.setMuted(false) }
        }
        voiceDelegate = delegate; voice.delegate = delegate
    }
    func refreshApps() {
        guard !running, !preparing, !stopping, !refreshingApps else { return }
        refreshingApps = true
        Task { @MainActor in
            defer { refreshingApps = false }
            do {
                let content = try await SCShareableContent.current
                var seen = Set<String>()
                availableApps = content.applications.compactMap { a in
                    guard !a.bundleIdentifier.isEmpty, a.bundleIdentifier != Bundle.main.bundleIdentifier,
                          seen.insert(a.bundleIdentifier).inserted else { return nil }
                    return CaptureApp(id: a.bundleIdentifier, name: a.applicationName)
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                if !availableApps.contains(where: { $0.id == selectedApp }) { selectedApp = "" }
                status = "可选择应用音频"
            } catch { status = "获取音频来源失败：\(error.localizedDescription)" }
        }
    }
    func start() {
        guard !running, !preparing, !stopping else { return }
        generation = UUID(); let gen = generation
        let chosen = mode, bundleID = selectedApp
        let systemLanguage = self.systemLanguage, micLanguage = self.micLanguage
        preparing = true; status = "准备本地语言模型（首次可能下载）"
        lines = []; pending = []; clearDrafts()
        systemGate = FinalSegmentGate(); micGate = FinalSegmentGate()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if chosen != .microphone {
                    let lane = CaptionLane(); self.systemLane = lane
                    let feed = try await lane.prepare(language: systemLanguage, engine: self.engine,
                        onResult: self.captionSink(for: .system), onError: { [weak self] e in self?.fail(e, gen: gen) })
                    try Task.checkCancellation()
                    self.systemFeed = feed
                    let capture = SystemCapture(onBuffer: { feed.send($0) }, onError: { [weak self] e in Task { @MainActor in self?.fail(e, gen: gen) } })
                    self.system = capture; try await capture.start(bundleID: bundleID)
                }
                if chosen != .system {
                    let lane = CaptionLane(); self.micLane = lane
                    let feed = try await lane.prepare(language: micLanguage, engine: self.engine, adaptiveMic: true,
                        onResult: self.captionSink(for: .microphone), onError: { [weak self] e in self?.fail(e, gen: gen) })
                    try Task.checkCancellation()
                    let capture = MicCapture(); self.mic = capture
                    try await capture.start(useVoiceProcessing: chosen == .dual, onBuffer: { feed.send($0) }, onError: { [weak self] message in Task { @MainActor in self?.fail(message, gen: gen) } })
                }
                try Task.checkCancellation()
                guard self.generation == gen else { return }
                self.preparing = false; self.running = true
                if self.mic?.voiceProcessingUnavailable == true {
                    self.status = "本地识别中 · 回声处理不可用"
                } else {
                    self.status = chosen == .system ? "本地识别中 · 实时预览" : "本地识别中 · 麦克风自适应"
                }
            } catch {
                if self.generation == gen { self.stop(message: "启动失败：\(error.localizedDescription)") }
            }
        }
    }
    private func fail(_ message: String, gen: UUID) { if gen == generation { stop(message: message) } }
    func stop(message: String = "已停止") {
        guard !stopping else { return }
        generation = UUID(); running = false; preparing = false; stopping = true
        voice.stopSpeaking(at: .immediate)
        startTask?.cancel(); work?.cancel(); work = nil; pending = []
        let startup = startTask; startTask = nil
        clearDrafts(); status = message
        for i in lines.indices where lines[i].translated.isEmpty { lines[i].translated = "（已停止翻译）" }
        // Stop already-active capture immediately, even if startup is currently
        // waiting for the other lane's language download or permission dialog.
        mic?.stop()
        systemFeed?.finish()
        Task { @MainActor in
            await system?.stop()
            await startup?.value
            let losses = (systemLane?.dropped ?? 0) + (micLane?.dropped ?? 0)
            // Defensive second stop for any capture objects created before cancellation.
            mic?.stop(); await system?.stop(); await systemLane?.stop(); await micLane?.stop()
            mic = nil; system = nil; systemLane = nil; micLane = nil; systemFeed = nil
            if losses > 0 { status += " · 丢失 \(losses) 个音频块" }
            stopping = false
        }
    }
    // Bind a lane to the current capture generation. Also used by the
    // silent fixture runner, which never starts a microphone or output device.
    func captionSink(for input: CaptionSource) -> CaptionSink {
        let gen = generation
        return { [weak self] text, final, end, direction, confidence in
            self?.receive(text, final, end, input: input, direction: direction, confidence: confidence, gen: gen)
        }
    }
    private func clearDrafts() {
        systemDirection = nil; micDirection = nil
        systemWorker.cancel()
        micWorker.cancel()
        systemDraft = ""; systemPreview = ""
        micDraft = ""; micPreview = ""
    }

    private func updateDraft(_ text: String, input: CaptionSource, direction: Direction, gen: UUID) {
        let system = input == .system
        let worker = system ? systemWorker : micWorker
        let previous = system ? systemDraft : micDraft
        let changed = (system ? systemDirection : micDirection) != direction
        guard changed || previous != text else { return }
        if changed { worker.cancel() }
        if system { systemDirection = text.isEmpty ? nil : direction }
        else { micDirection = text.isEmpty ? nil : direction }
        if system { systemDraft = text } else { micDraft = text }
        if changed || text.isEmpty || !text.hasPrefix(previous) {
            if system { systemPreview = "" } else { micPreview = "" }
        }
        guard text.rangeOfCharacter(from: .alphanumerics) != nil else { worker.cancel(); return }
        worker.submit(text, direction: direction, spoken: true, engine: engine) { [weak self] result in
            guard let self, self.generation == gen, case .success(let value) = result else { return }
            if system, self.systemDirection == direction, self.systemDraft.hasPrefix(text) { self.systemPreview = value.text }
            if !system, self.micDirection == direction, self.micDraft.hasPrefix(text) { self.micPreview = value.text }
        }
    }

    private func receive(_ text: String, _ final: Bool, _ end: Double, input: CaptionSource, direction: Direction, confidence: Double?, gen: UUID) {
        guard gen == generation else { return }
        let gate = input == .system ? systemGate : micGate
        guard gate.isNew(end: end) else { return }
        updateDraft(final ? "" : text, input: input, direction: direction, gen: gen)
        guard final else { return }
        guard input == .system ? systemGate.accept(text: text, final: final, end: end) : micGate.accept(text: text, final: final, end: end) else { return }
        // Confidence is only a warning signal, never a correctness percentage.
        let line = Caption(input: input, source: text, direction: direction, uncertain: (confidence ?? 1) < 0.5)
        lines.append(line)
        if lines.count > 100 { lines.removeFirst(lines.count - 100) }
        if pending.count >= 30 {
            if let i = lines.firstIndex(where: { $0.id == line.id }) { lines[i].translated = "（翻译队列已满，保留原文）" }
            return
        }
        pending.append(line.id)
        guard work == nil else { return }
        work = Task { @MainActor in
            while !Task.isCancelled, gen == generation, !pending.isEmpty {
                let id = pending.removeFirst()
                guard let line = lines.first(where: { $0.id == id }) else { continue }
                do {
                    let result = try await engine.translate(line.source, direction: line.direction, spoken: true)
                    guard gen == generation, !Task.isCancelled else { break }
                    if let index = lines.firstIndex(where: { $0.id == id }) {
                        var completed = line
                        completed.translated = result.text
                        completed.provider = result.displayProvider
                        lines[index] = completed
                    }
                    // Only one-way system playback while the microphone is inactive.
                    // The same-process digital stream is excluded by ScreenCaptureKit.
                    // Skip if the voice is busy rather than building unbounded delayed playback.
                    if running, line.input == .system, mode == .system, speakSystemTranslations, !voice.isSpeaking {
                        let utterance = AVSpeechUtterance(string: result.text)
                        utterance.voice = AVSpeechSynthesisVoice(language: line.direction.targetLocale)
                        // Some system synthesizers may render in a helper process.
                        // Mute captured frames during playback rather than trusting process
                        // exclusion alone. This sacrifices overlapping source speech.
                        systemFeed?.setMuted(true)
                        voice.speak(utterance)
                    }
                } catch {
                    guard gen == generation, !Task.isCancelled else { break }
                    if let index = lines.firstIndex(where: { $0.id == id }) { lines[index].translated = "（\(error.localizedDescription)）" }
                }
            }
            if gen == generation { work = nil }
        }
    }
}
