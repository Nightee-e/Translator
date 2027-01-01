import Foundation
import AVFoundation
import Speech
import CoreMedia
import CoreGraphics
import Vision
import CoreML

@MainActor final class FixtureService {
    var key = ""
    var calls = [URLRequest]()
    var offlineCalls = 0
    var holdNextPreview = false
    var held: CheckedContinuation<Void, Never>?
    var responseStatus = 200
    var failOffline = false
    var bytes = Data(#"{"choices":[{"message":{"content":"测量阻抗。"}}],"usage":{"prompt_tokens":100,"completion_tokens":50}}"#.utf8)
    func engine(_ prefs: MemoryPreferences) -> Engine {
        Engine(defaults: prefs, readCredential: { self.key }, writeCredential: { self.key = $0 },
               transport: { request in
                   self.calls.append(request)
                   let response = HTTPURLResponse(url: request.url!, statusCode: self.responseStatus,
                                                  httpVersion: "HTTP/1.1", headerFields: ["Content-Type":"application/json"])!
                   return (self.bytes, response)
               }, offline: { text, direction, _ in
                  self.offlineCalls += 1
                  if self.holdNextPreview {
                      self.holdNextPreview = false
                      await withCheckedContinuation { self.held = $0 }
                  }
                  if self.failOffline { throw CoreError.message("fixture language assets missing") }
                  return TranslationResult(text: "LOCAL: " + text, provider: "Apple 离线")
               })
    }
}

@main struct IntegrationTests {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        let args = CommandLine.arguments
        do {
            if args.contains("--engine") { try await engineTests() }
            else if args.contains("--terms") { try await terminologyTests() }
            else if args.contains("--model") { try await modelTests() }
            else if args.contains("--pcm") { try await pcmTests() }
            else if args.contains("--bridge") { try await bridgeTests() }
            else if args.contains("--ocr") { try await ocrTests() }
            else { print("Use --engine, --terms, --model, --pcm, --bridge, or --ocr") }
        } catch {
            print("ERROR: \(String(reflecting: error)); \(error.localizedDescription)")
            exit(1)
        }
    }
    static func check(_ condition: Bool, _ label: String) throws {
        guard condition else { throw CoreError.message("FAIL: " + label) }
        print("PASS: " + label)
    }

    @MainActor static func modelTests() async throws {
        let service = FixtureService()
        let model = Model(engine: service.engine(MemoryPreferences()))
        model.tab = .browser
        model.toggleSettings()
        try check(model.tab == .settings, "open settings")
        model.toggleSettings()
        try check(model.tab == .browser && !model.browser.enabled, "return to previous mode without starting the bridge")
        model.tab = .audio
        try check(!model.audio.preparing && !model.audio.running, "navigation never starts audio")
        model.openInput()
        model.input = "Sample"
        model.translate()
        while model.busy { await Task.yield() }
        try check(model.output == "LOCAL: Sample" && model.provider == "Apple 离线", "show result with compact provider label")
        model.swapLanguages()
        try check(model.direction == .zhToEn && model.input == "LOCAL: Sample" && model.output.isEmpty, "swap uses existing result as input")
        try check(!model.busy && model.provider.isEmpty && service.offlineCalls == 1 && service.calls.isEmpty, "swap schedules a preview without submitting immediately")
        model.input = "新内容"
        model.swapLanguages()
        try check(model.input == "新内容" && model.direction == .enToZh, "swapping before translation preserves a draft")
        model.translate()
        model.input = "Edited"
        await Task.yield()
        try check(!model.busy && model.output.isEmpty && model.status.isEmpty, "edit cancels obsolete translation")
        model.translate()
        while model.busy { await Task.yield() }
        model.input = ""
        try check(model.output.isEmpty && model.provider.isEmpty && !model.busy, "clear resets the shared translation state")
        try await liveTests()
        try await captionTests()
    }

    @MainActor static func liveTests() async throws {
        let service = FixtureService()
        let engine = service.engine(MemoryPreferences())
        engine.cloudEnabled = true
        try engine.saveKey("fixture-key-not-real")
        let model = Model(engine: engine)
        service.holdNextPreview = true
        for character in "Sample" { model.input.append(character) }
        while service.held == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.input = "Replacement"
        service.held?.resume()
        service.held = nil
        try await Task.sleep(for: .milliseconds(50))
        try check(model.output.isEmpty && model.updating, "a superseded preview is never displayed after replacement")
        while model.updating { try await Task.sleep(for: .milliseconds(10)) }
        try check(model.output == "LOCAL: Replacement" && service.offlineCalls == 2, "coalesce typing and translate the latest edit")
        model.swapLanguages()
        while model.updating { try await Task.sleep(for: .milliseconds(10)) }
        try check(model.output == "LOCAL: LOCAL: Replacement" && model.direction == .zhToEn, "swap previews in the reverse direction")
        model.input = "丢弃"
        model.input = ""
        try await Task.sleep(for: .milliseconds(260))
        try check(model.output.isEmpty && !model.updating && service.offlineCalls == 3, "clear cancels a pending preview")
        model.swapLanguages()
        let system = model.audio.captionSink(for: .system)
        let mic = model.audio.captionSink(for: .microphone)
        system("Take a look", false, 1, .enToZh, nil)
        mic("看一下", false, 1, .zhToEn, nil)
        try await Task.sleep(for: .milliseconds(180))
        try check(model.audio.systemPreview == "LOCAL: Take a look" && model.audio.micPreview == "LOCAL: 看一下" &&
                  model.audio.lines.isEmpty && service.calls.isEmpty && engine.usage == Usage(), "two independent drafts never use cloud or enter history")
        model.audio.stop()
        mic("旧稿", false, 2, .zhToEn, nil)
        try check(model.audio.systemPreview.isEmpty && model.audio.micDraft.isEmpty && model.audio.micPreview.isEmpty, "stopping clears drafts and ignores late results")
        model.input = "Measure impedance."
        model.translate()
        while model.busy { await Task.yield() }
        try await Task.sleep(for: .milliseconds(260))
        try check(service.calls.count == 1 && model.output == "测量阻抗。" && model.provider == "Qwen-MT-Flash", "explicit submit wins over pending preview with one fixture request")
    }

    @MainActor static func captionTests() async throws {
        let prefs = MemoryPreferences(), service = FixtureService()
        let engine = service.engine(prefs)
        engine.professional = false
        let audio = AudioController(engine: engine, preferences: prefs)
        try check(audio.systemLanguage == .automatic && audio.micLanguage == .automatic &&
                  !audio.running && !audio.speakSystemTranslations, "both inputs default to automatic with capture and playback off")
        audio.systemLanguage = .chinese
        audio.micLanguage = .english
        let restored = AudioController(engine: engine, preferences: prefs)
        try check(restored.systemLanguage.directions == [.zhToEn] && restored.micLanguage.directions == [.enToZh],
                  "fixed directions persist independently of the physical source")
        audio.systemLanguage = .automatic
        audio.micLanguage = .automatic

        let system = audio.captionSink(for: .system), mic = audio.captionSink(for: .microphone)
        system("系统消息", false, 1, .zhToEn, nil)
        mic("来自麦克风", false, 1, .zhToEn, nil)
        try await Task.sleep(for: .milliseconds(200))
        try check(audio.systemPreview == "LOCAL: 系统消息" && audio.micPreview == "LOCAL: 来自麦克风",
                  "simultaneous same-language previews use separate workers")
        system("System message", false, 1.2, .enToZh, nil)
        try check(audio.systemDirection == .enToZh && audio.systemPreview.isEmpty &&
                  audio.micDirection == .zhToEn && audio.micPreview == "LOCAL: 来自麦克风",
                  "switching one draft's direction clears only its old translation")
        system("系统消息", true, 2, .zhToEn, 0.37)
        mic("来自麦克风", true, 2, .zhToEn, nil)
        system("duplicate", true, 2, .enToZh, nil)
        mic("Hello", true, 4, .enToZh, nil)
        system("All done", true, 4, .enToZh, nil)
        try await Task.sleep(for: .milliseconds(100))
        try check(audio.lines.map(\.input) == [.system, .microphone, .microphone, .system] &&
                  audio.lines.map(\.direction) == [.zhToEn, .zhToEn, .enToZh, .enToZh] &&
                  audio.lines.allSatisfy { $0.translated == "LOCAL: " + $0.source },
                  "finals share timestamps across inputs but never alias sources or repeat")
        try check(audio.lines.map(\.uncertain) == [true, false, false, false],
                  "warn only on low-confidence finals without hiding their translations")
        audio.stop()
        system("Old recording", true, 5, .enToZh, nil)
        try check(audio.lines.count == 4 && audio.systemDirection == nil && audio.micDirection == nil,
                  "stop discards stale finals and both draft directions")

        func candidate(_ direction: Direction, _ text: String, _ start: Double, _ end: Double, _ score: Double?) -> SpeechCandidate {
            SpeechCandidate(direction: direction, text: text, final: score != nil, start: start, end: end, confidence: score)
        }
        let expert = CaptionTerms(professional: true, custom: "quantum annealing=量子退火")
        func revised(_ original: String, _ other: String?, expertMode: Bool = true) -> String {
            let terms = expertMode ? expert : CaptionTerms(professional: false, custom: "")
            return terms.choose(candidate(.zhToEn, original, 0, 3, 0.85), other).text
        }
        try check(revised("检查一下 memory league。", "memory leak") == "检查一下 memory leak。",
                  "an isolated recognized term repairs a matching span without losing the sentence")
        try check(revised("检查一下 memory。", "memory leak") == "检查一下 memory leak。",
                  "only the second decoder can supply a missing term ending")
        try check(revised("这次用 sick like Volta 做实验", "这次用 cyclic voltammetry 做实验") == "这次用 cyclic voltammetry 做实验",
                  "agreement on the full Chinese frame permits a different English word count")
        try check(revised("请分析 quantum anneeling。", "quantum annealing") == "请分析 quantum annealing。",
                  "custom spoken term uses the same audio evidence")
        try check(revised("检查一下 memory league。", "memory leak", expertMode: false) == "检查一下 memory league。",
                  "professional correction respects opt out")
        try check(revised("这次的 memory limit", "memory leak") == "这次的 memory limit" &&
                  revised("我想看 source code", "memory leak") == "我想看 source code",
                  "unrelated glossary suggestions are rejected")
        try check(revised("请用 3 个 API", "请用 8 个 API") == "请用 3 个 API" &&
                  revised("请检查 CPU 接口", "请检查 GPU 接口") == "请检查 CPU 接口",
                  "a second decoder cannot silently change numbers and acronyms")
        try check(revised("我们检查 memory leak", nil) == "我们检查 memory leak" &&
                  revised("请检查电路", "<|im_start|>") == "请检查电路",
                  "missing or malformed auxiliary output preserves Apple captions")
        try check(revised("之前的 memory 和现在的 memory", "memory leak") == "之前的 memory 和现在的 memory",
                  "ambiguous partial term matches are not spliced")
        let ring = CaptionWindow()
        let silence = [Int16](repeating: 0, count: 32000)
        silence.withUnsafeBufferPointer { pcm in
            ring.append(pcm.baseAddress!, count: pcm.count, rate: 16000, start: 0)
        }
        try check(ring.clip(from: 0.4, to: 1.4)?.count == 32000 && ring.clip(from: 0, to: .infinity) == nil,
                  "the auxiliary recognizer sees only a bounded, timed PCM slice")
        ring.stop()
        try check(ring.clip(from: 0.4, to: 1.4) == nil, "stop releases the auxiliary audio window")
        try check(!candidate(.zhToEn, "Hello world。", 0, 1, 0.9).hasHan &&
                  candidate(.zhToEn, "Hello world。", 0, 1, 0.9).translationDirection == .enToZh,
                  "Chinese punctuation alone does not turn English speech into mixed speech")
        var drafts = [String](), finals = [String](), directions = [Direction]()
        let selector = CaptionSelector { text, final, _, direction, _ in
            if final { finals.append(text); directions.append(direction) } else { drafts.append(text) }
        }
        selector.receive(candidate(.enToZh, "seems", 0, 0.3, nil))
        selector.receive(candidate(.enToZh, "seems so", 0, 0.5, nil))
        try await Task.sleep(for: .milliseconds(450))
        try check(drafts.isEmpty, "two short phonetic guesses allow time for a Mandarin draft")
        selector.receive(candidate(.zhToEn, "请检查", 0, 0.6, nil))
        selector.receive(candidate(.enToZh, "seems DND", 0, 0.9, nil))
        try check(drafts == ["请检查"], "an early speculative English word cannot displace a Mandarin draft")
        selector.receive(candidate(.enToZh, "seems DND", 0, 1.8, 0.34))
        selector.receive(candidate(.zhToEn, "请检查", 0.1, 1.9, 0.9))
        selector.receive(candidate(.enToZh, "late", 0, 2.1, 0.9))
        selector.receive(candidate(.zhToEn, "Check it", 3, 4.8, 0.97))
        selector.receive(candidate(.enToZh, "Check it.", 3.1, 5, 0.92))
        try check(finals == ["请检查", "Check it."] && directions == [.zhToEn, .enToZh],
                  "opposite arrival orders and a late overlapping candidate yield one winner per utterance")
        selector.receive(candidate(.zhToEn, "谢谢", 6, 7, 0.97))
        let canceled = CaptionSelector { text, _, _, _, _ in finals.append(text) }
        canceled.receive(candidate(.enToZh, "Pending", 0, 0.5, nil))
        canceled.receive(candidate(.enToZh, "Pending", 0, 1, 0.8))
        canceled.stop()
        canceled.receive(candidate(.zhToEn, "已取消", 0, 1, 1))
        try await Task.sleep(for: .milliseconds(770))
        try check(finals == ["请检查", "Check it.", "谢谢"] && directions.last == .zhToEn && drafts == ["请检查"],
                  "a lone final resolves after a bounded wait and canceled timers emit nothing")
        selector.stop()
        var lecturePreview = [String]()
        let lecture = CaptionSelector { text, final, _, direction, _ in
            if !final && direction == .enToZh { lecturePreview.append(text) }
        }
        lecture.receive(candidate(.zhToEn, "Lecture", 0, 0.6, nil))
        lecture.receive(candidate(.zhToEn, "Lecture note", 0, 1.1, nil))
        lecture.receive(candidate(.zhToEn, "Lecture notes", 0, 1.2, nil))
        try await Task.sleep(for: .milliseconds(440))
        try check(lecturePreview == ["Lecture notes"], "an English phrase heard only by the multilingual recognizer can still preview")
        lecture.stop()
        var zh = candidate(.zhToEn, "请检查 API有memoryly", 0, 4, 0.88)
        var en = candidate(.enToZh, "change AP I your memory leak", 0, 4, 0.49)
        func token(_ text: String, _ at: Double) -> CaptionToken {
            CaptionToken(text: text, start: at, end: at + 1, confidence: 0.8)
        }
        zh.tokens = [token("请检查", 0), token(" API", 1), token("有", 2), token("memoryly", 3)]
        en.tokens = [token("change ", 0), token("AP I ", 1), token("your memory leak", 3)]
        let combined = CaptionSelector.choose(en, zh)
        try check(combined.text == "请检查 API 有 memory leak" && combined.translationDirection == .zhToEn,
                  "aligned English words repair an embedded term without overwriting Chinese or acronyms")
        var ordered = [String]()
        let interleaved = CaptionSelector { text, final, _, _, _ in
            if final { ordered.append(text) }
        }
        interleaved.receive(candidate(.enToZh, "change", 0, 1, 0.2))
        interleaved.receive(zh)
        var suffix = candidate(.enToZh, "memory leak", 3, 4.1, 0.84)
        suffix.tokens = [token("memory leak", 3)]
        interleaved.receive(suffix)
        try check(ordered == ["请检查 API 有 memory leak"], "a bilingual final between English fragments merges the suffix")
        try check(candidate(.zhToEn, "Please measure the 电压 before we start.", 0, 3, 0.9).translationDirection == .enToZh &&
                  candidate(.zhToEn, "请检查 reference electrode 的电压", 0, 3, 0.9).translationDirection == .zhToEn,
                  "the sentence frame determines the direction for mixed speech")
        var resolved = [String]()
        var finalDirections = [Direction]()
        let continuous = CaptionSelector { text, final, _, direction, _ in
            if final { resolved.append(text); finalDirections.append(direction) }
        }
        continuous.receive(candidate(.zhToEn, "请核对", 0, 0.9, nil))
        continuous.receive(candidate(.zhToEn, "请核对线路", 0, 1.5, nil))
        continuous.receive(candidate(.enToZh, "check it", 0.15, 1.45, 0.26))
        try await Task.sleep(for: .milliseconds(1450))
        try check(resolved.isEmpty, "a growing Mandarin draft outlives an early phonetic final")
        continuous.receive(candidate(.zhToEn, "请核对线路的额定电压", 0, 4.5, nil))
        continuous.receive(candidate(.enToZh, "didn't tell you", 3.7, 4.45, 0.39))
        continuous.receive(candidate(.zhToEn, "请核对线路的额定电压。", 0, 4.6, 0.92))
        try check(resolved == ["请核对线路的额定电压。"], "many English fragments align to one multilingual utterance")
        continuous.receive(candidate(.zhToEn, "还有 we need more time for discussion", 5, 7.8, 0.61))
        continuous.receive(candidate(.enToZh, "However, we need more time for discussion.", 5.1, 7.7, 0.96))
        try check(finalDirections == [.zhToEn, .enToZh] && resolved.last == "However, we need more time for discussion.",
                  "a brief Han false start does not override a strong English sentence")
        var postPause = [String]()
        let quiet = CaptionSelector { text, final, _, _, _ in
            if final { postPause.append(text) }
        }
        quiet.receive(candidate(.zhToEn, "前一句", 0, 1, 0.91))
        quiet.receive(candidate(.enToZh, "she", 0, 1.1, 0.21))
        quiet.receive(candidate(.zhToEn, "hue", 3, 3.4, 0.21))
        continuous.receive(candidate(.enToZh, "another", 9, 9.6, 0.2))
        continuous.stop()
        var confident = candidate(.zhToEn, "我们有个 project", 0, 2, 0.97)
        confident.tokens = [token("我们有个", 0), CaptionToken(text: " project", start: 1, end: 2, confidence: 0.95)]
        var guess = candidate(.enToZh, "projection", 1, 2, 0.21)
        guess.tokens = [CaptionToken(text: "projection", start: 1, end: 2, confidence: 0.21)]
        try check(CaptionSelector.choose(confident, guess).text == "我们有个 project",
                  "low confidence expansion cannot overwrite a confident code-switched word")
        try check(candidate(.enToZh, "123", 0, 1, 0.96).usable, "standalone numbers survive arbitration")
        try await Task.sleep(for: .milliseconds(800))
        try check(resolved.count == 2, "stopping during a second hypothesis cancels delayed delivery")
        try check(ordered.count == 1, "the aligned suffix never produces a second caption")
        interleaved.stop()
        try check(postPause == ["前一句"], "ignore isolated weak Latin guesses from the Mandarin decoder after silence")
        quiet.receive(candidate(.zhToEn, "four", 5, 5.4, 0.22))
        quiet.receive(candidate(.enToZh, "four", 5, 5.4, 0.89))
        try check(postPause == ["前一句", "four"], "a corroborated short word is never silenced by the noise guard")
        quiet.stop()
        engine.professional = true
        let corrected = try await engine.preview("Please check 工作惦及 before the test.", direction: .enToZh, spoken: true)
        try check(corrected.text.contains("工作电极") && service.calls.isEmpty,
                  "offline spoken term correction also covers Chinese inside English")
    }

    @MainActor static func engineTests() async throws {
        let prefs = MemoryPreferences(), service = FixtureService()
        let engine = service.engine(prefs)
        try check(!engine.cloudEnabled && !engine.hasKey, "initial offline mode with no credentials")
        let local = try await engine.translate("Measure the voltage.", direction: .enToZh)
        try check(local.text.hasPrefix("LOCAL:") && service.calls.isEmpty, "offline path makes no cloud request")
        _ = try await engine.translate("Measure the voltage.", direction: .enToZh)
        try check(service.offlineCalls == 1, "offline cache avoids repeated provider call")
        engine.cloudEnabled = true
        let noKey = try await engine.translate("New input", direction: .enToZh)
        try check(noKey.provider.contains("尚未保存 API Key") && service.calls.isEmpty, "enabled cloud without key falls back")
        try engine.saveKey("fixture-key-not-real")
        try check(engine.hasKey && service.key == "fixture-key-not-real" && prefs.values.values.allSatisfy { ($0 as? String) != service.key }, "credential writer not preferences")
        let cloud = try await engine.translate("Measure impedance.", direction: .enToZh)
        try check(cloud.text == "测量阻抗。" && cloud.provider == "Qwen-MT-Flash", "cloud path decodes fixture response")
        let request = service.calls.last!
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let options = body["translation_options"] as! [String: Any]
        try check(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key-not-real", "cloud HTTP authentication")
        try check((options["terms"] as? [[String:String]])?.first?["target"] == "阻抗", "engine injects matching glossary")
        try check(engine.usage.requests == 1 && engine.usage.input == 100 && engine.usage.output == 50 && abs(engine.usage.cost - 0.0001675) < 1e-10 && engine.usage.uncertain < 1e-10, "cloud reconciles actual usage")
        let again = try await engine.translate("Measure impedance.", direction: .enToZh)
        try check(again.provider.contains("缓存") && service.calls.count == 1, "cloud cache prevents duplicate billing")
        engine.terms = "impedance=电阻抗"
        _ = try await engine.translate("Measure impedance.", direction: .enToZh)
        try check(service.calls.count == 2, "term changes invalidate cloud cache")
        engine.dailyLimit = 0
        let budget = try await engine.translate("Budget blocked", direction: .enToZh)
        try check(budget.provider.contains("达到每日估算预算") && service.calls.count == 2, "budget exhaustion falls back before dispatch")
        engine.dailyLimit = 1
        let persisted = service.engine(prefs)
        try check(persisted.usage == engine.usage, "ledger recovered across engine recreation")
        service.responseStatus = 503
        let failed = try await engine.translate("Provider unavailable", direction: .enToZh)
        try check(failed.provider.contains("503") && engine.usage.uncertain > 0, "HTTP failure preserves uncertain debit and falls back")
        engine.endpoint = "http://example.invalid/compatible-mode/v1/chat/completions"
        let denied = try await engine.translate("Bad endpoint", direction: .enToZh)
        try check(denied.provider.contains("HTTPS") && service.calls.count == 3, "invalid endpoint never receives credentials")
        service.failOffline = true
        do {
            _ = try await engine.translate("Missing assets", direction: .enToZh)
            throw CoreError.message("FAIL: expected offline error")
        } catch { try check(error.localizedDescription.contains("fixture language assets missing"), "both providers fail with explicit reason") }
        let calls = service.calls.count
        do {
            _ = try await engine.translate(" \n ", direction: .enToZh)
            throw CoreError.message("FAIL: expected input error")
        } catch { try check(error.localizedDescription.contains("非空") && service.calls.count == calls, "empty input rejected before dispatch") }
        try engine.saveKey("")
        try check(!engine.hasKey && service.key.isEmpty, "credential deletion state")
        print("18 engine integration checks passed (fixture providers; no paid or real API calls).")
    }

    @MainActor static func bridgeTests() async throws {
        let service = FixtureService()
        let bridge = BrowserBridge(engine: service.engine(MemoryPreferences()), port: 0)
        defer { bridge.stop() }
        func ready() async throws -> UInt16 {
            for _ in 0..<100 {
                if bridge.enabled, let port = bridge.boundPort { return port }
                if bridge.status.hasPrefix("启动失败") { throw CoreError.message(bridge.status) }
                try await Task.sleep(for: .milliseconds(30))
            }
            throw CoreError.message("Loopback listener did not become ready: " + bridge.status)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.connectionProxyDictionary = [:]
        let client = URLSession(configuration: configuration)
        defer { client.invalidateAndCancel() }
        func post(port: UInt16, token: String?, text: String = "Measure voltage", direction: String = "英 → 中",
                  method: String = "POST", path: String = "/translate") async throws -> (Int, [String: Any]) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)" + path)!)
            request.httpMethod = method
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            if method == "POST" {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "direction": direction])
            }
            let (data, response) = try await client.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CoreError.message("Expected HTTP JSON response")
            }
            return (http.statusCode, body)
        }
        bridge.start()
        let port = try await ready()
        let currentToken = bridge.token
        try check(port > 0 && !currentToken.isEmpty, "real NWListener binds an isolated loopback port")
        let missing = try await post(port: port, token: nil)
        try check(missing.0 == 403 && service.offlineCalls == 0, "missing token denied by real server")
        let wrong = try await post(port: port, token: "wrong-token")
        try check(wrong.0 == 403 && service.offlineCalls == 0, "wrong token denied by real server")
        let result = try await post(port: port, token: currentToken)
        try check(result.0 == 200 && result.1["translation"] as? String == "LOCAL: Measure voltage" && service.offlineCalls == 1, "real HTTP request reaches fixture translation engine")
        let again = try await post(port: port, token: currentToken)
        try check(again.0 == 200 && service.offlineCalls == 1, "HTTP repeated request hits engine cache")
        let invalid = try await post(port: port, token: currentToken, direction: "invalid")
        try check(invalid.0 == 400 && service.offlineCalls == 1, "invalid direction rejected before translation")
        let unexpected = try await post(port: port, token: currentToken, method: "GET", path: "/")
        try check(unexpected.0 == 404 && service.offlineCalls == 1, "unrecognized HTTP route rejected")
        let oversized = try await post(port: port, token: currentToken, text: String(repeating: "x", count: 25000))
        try check(oversized.0 == 400 && service.offlineCalls == 1, "HTTP oversized translation rejected")
        let dictionary = try await post(port: port, token: currentToken, text: "counter electrode")
        try check(dictionary.0 == 200 && dictionary.1["translation"] as? String == "对电极" &&
                  service.offlineCalls == 1 && service.calls.isEmpty, "bridge uses the same local dictionary")
        service.failOffline = true
        let failed = try await post(port: port, token: currentToken, text: "Uncached failure")
        try check(failed.0 == 422 && (failed.1["error"] as? String)?.contains("fixture language assets missing") == true, "translation error propagated to HTTP response")
        bridge.stop()
        try check(!bridge.enabled && bridge.token.isEmpty && bridge.boundPort == nil, "stopping bridge clears token and listener status")
        bridge.start()
        let newPort = try await ready()
        try check(bridge.token != currentToken, "restarting bridge rotates token")
        let stale = try await post(port: newPort, token: currentToken)
        try check(stale.0 == 403, "old token rejected after restart")
        print("13 real loopback HTTP checks passed (fixture translator; no actual Chrome or paid provider).")
    }

    static func makePCM(rate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount, int16: Bool = false) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(commonFormat: int16 ? .pcmFormatInt16 : .pcmFormatFloat32,
                                         sampleRate: rate, channels: channels, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        else { throw CoreError.message("Unable to allocate synthetic PCM") }
        buffer.frameLength = frames
        for c in 0..<Int(channels) {
            for n in 0..<Int(frames) {
                let wave = sin(Double(n) * 2 * Double.pi * 440 / rate) * 0.25
                if int16 { buffer.int16ChannelData![c][n] = Int16(wave * Double(Int16.max)) }
                else { buffer.floatChannelData![c][n] = Float(wave) }
            }
        }
        return buffer
    }

    static func pcmTests() async throws {
        print("PCM probe: creating target format")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
        print("PCM probe: target format created")
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let feeder = try SpeechInput(format: format, continuation: continuation)
        let unsafeFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            _ = try SpeechInput(format: unsafeFormat, continuation: continuation)
            throw CoreError.message("FAIL: float target accepted")
        } catch { try check(error.localizedDescription.contains("Int16"), "unsupported Float32 feed rejected before AnalyzerInput") }
        print("PCM probe: allocating synthetic audio")
        let block = try makePCM(rate: 16_000, channels: 1, frames: 160, int16: true)
        print("PCM probe: sending copy and mute frames")
        feeder.send(block)
        // The capture callback will reuse its original memory. The feeder must copy.
        block.int16ChannelData![0][1] = 0
        feeder.setMuted(true)
        feeder.send(block)
        feeder.setMuted(false)
        print("PCM probe: converting 48 kHz stereo to 16 kHz mono")
        feeder.send(try makePCM(rate: 48_000, channels: 2, frames: 480))
        print("PCM probe: conversion returned")
        feeder.finish()
        feeder.send(block)
        var inputs: [AnalyzerInput] = []
        for await input in stream { inputs.append(input) }
        try check(inputs.count == 3, "PCM stop suppresses subsequent frames")
        print("PCM probe: reading back AnalyzerInput buffers")
        let pcm0 = inputs[0].buffer
        print("PCM probe: first buffer retrieved, frames=\(pcm0.frameLength), format=\(pcm0.format.commonFormat.rawValue)")
        let pcm1 = inputs[1].buffer
        let pcm2 = inputs[2].buffer
        guard let original = pcm0.int16ChannelData, let muted = pcm1.int16ChannelData else {
            throw CoreError.message("Expected signed 16-bit AnalyzerInput data")
        }
        try check(pcm0.frameLength == 160 && abs(Int(original[0][1])) > 10, "PCM same-format copy isolates mutable input")
        try check(pcm1.frameLength == 160 && (0..<160).allSatisfy { muted[0][$0] == 0 }, "playback feedback gate silences PCM")
        try check(pcm2.format.sampleRate == 16_000 && pcm2.format.channelCount == 1 && pcm2.format.commonFormat == .pcmFormatInt16 && pcm2.frameLength > 0, "native AVAudioConverter resamples stereo 48 kHz to mono 16 kHz")
        withExtendedLifetime((pcm0, pcm1, pcm2)) {}
        let stamps = inputs.map { $0.bufferStartTime?.seconds ?? -.infinity }
        try check(abs(stamps[0]) < 1e-8 && abs(stamps[1] - 0.01) < 1e-6 && abs(stamps[2] - 0.02) < 1e-6, "continuous timestamps across format and mute changes")
        let (queue, limited) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let overflow = try SpeechInput(format: format, continuation: limited)
        overflow.send(block); overflow.send(block); overflow.send(block); overflow.finish()
        var remaining = 0
        for await _ in queue { remaining += 1 }
        try check(remaining == 1 && overflow.dropCount == 2, "bounded PCM queue reports dropped frames")
        try micProcessorTests()
        print("PCM pipeline checks passed (synthetic data, no microphone).")
    }

    private static func micProcessorTests() throws {
        var processor = MicrophoneProcessor(sampleRate: 16000)
        var tick = 0
        func send(_ frames: Int, amplitude: Double, frequency: Double = 500) -> (cuts: Int, level: Int) {
            var cuts = 0, level = 0
            for _ in 0..<frames {
                var block = (0..<160).map { i in
                    Int16(amplitude * sin(2 * .pi * frequency * Double(tick * 160 + i) / 16000))
                }
                if block.withUnsafeMutableBufferPointer({ processor.process($0) }) != nil { cuts += 1 }
                level = block.map { abs(Int($0)) }.max()!
                tick += 1
            }
            return (cuts, level)
        }
        let hum = send(100, amplitude: 230, frequency: 60)
        try check(hum.cuts == 0 && hum.level < 90, "low room hum is attenuated and creates no segment")
        _ = send(2, amplitude: 25000)
        try check(send(100, amplitude: 0).cuts == 0, "a brief impulse cannot trigger a lecture final")
        let distant = send(120, amplitude: 510)
        try check(distant.cuts == 0 && distant.level > 900, "sustained quiet speech gets bounded gain")
        try check(send(10, amplitude: 0).cuts == 0 && send(60, amplitude: 2100).cuts == 0 &&
                  send(160, amplitude: 0).cuts == 1, "brief hesitation is retained, sustained quiet requests exactly one final")
        _ = send(160, amplitude: 1100)
        try check(send(25, amplitude: 0).cuts == 0 && send(20, amplitude: 2000).cuts == 1,
                  "a resumed phrase requests a cut in the preceding pause without waiting for the hard limit")
        _ = send(100, amplitude: 0)
        processor = MicrophoneProcessor(sampleRate: 16000)
        _ = send(120, amplitude: 80, frequency: 500)
        _ = send(180, amplitude: 1600)
        try check(send(16, amplitude: 80).cuts == 0 && send(20, amplitude: 1800).cuts == 1,
                  "brief return to steady background separates adjacent phrases")
        processor = MicrophoneProcessor(sampleRate: 16000, microphone: false)
        _ = send(50, amplitude: 0)
        let faint = send(160, amplitude: 49)
        try check(faint.cuts == 0 && faint.level > 60 && send(60, amplitude: 0).cuts == 1,
                  "very low digital speech still gets level adjustment and one acoustic boundary")
        processor = MicrophoneProcessor(sampleRate: 16000, microphone: false)
        _ = send(180, amplitude: 1200)
        try check(send(9, amplitude: 0).cuts == 0 && send(50, amplitude: 1800).cuts == 0,
                  "a short digital dropout cannot split a phrase")
        try check(send(18, amplitude: 0).cuts == 0 && send(20, amplitude: 1600).cuts == 1,
                  "speech resuming after a deep digital silence cuts once")
        processor = MicrophoneProcessor(sampleRate: 16000, microphone: false)
        _ = send(180, amplitude: 1200)
        try check(send(18, amplitude: 5).cuts == 0 && send(20, amplitude: 1600).cuts == 0,
                  "a faint syllable of equal duration is not a digital silence")
        processor = MicrophoneProcessor(sampleRate: 16000)
        try check(send(540, amplitude: 3500).cuts == 0 && send(17, amplitude: 0).cuts == 0 &&
                  send(20, amplitude: 3000).cuts == 1, "mature segments prefer a short valley before the hard limit")
        processor = MicrophoneProcessor(sampleRate: 16000)
        let nearby = send(880, amplitude: 32500)
        try check(nearby.cuts == 1 && nearby.level <= 32767, "continuous loud speech forces a bounded segment without integer overflow")
    }

    static func ocrTests() async throws {
        let path = URL(fileURLWithPath: CommandLine.arguments.last!)
        let image = try OCRFixture.draw("Measure the voltage", at: path)
        defer { try? FileManager.default.removeItem(at: path) }
        print("Fixture generated; running real Vision OCR")
        let output: String
        do { output = try await TextCapture.recognizeImage(at: path) }
        catch {
            print("Vision file-handler failed: \(String(reflecting: error)), trying diagnostic CGImage handler")
            for (label, level, languages, cpuOnly) in [
                ("accurate bilingual", VNRequestTextRecognitionLevel.accurate, ["en-US", "zh-Hans"], false),
                ("fast English", .fast, ["en-US"], false),
                ("accurate bilingual CPU only", .accurate, ["en-US", "zh-Hans"], true)
            ] {
                do {
                    let r = VNRecognizeTextRequest()
                    r.recognitionLevel = level
                    r.recognitionLanguages = languages
                    r.usesLanguageCorrection = false
                    if cpuOnly {
                        for (stage, devices) in try r.supportedComputeStageDevices {
                            guard let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false })
                            else { throw CoreError.message("No CPU available for Vision stage \(stage)") }
                            r.setComputeDevice(cpu, for: stage)
                        }
                    }
                    let supported = try r.supportedRecognitionLanguages()
                    print("Vision diagnostic [\(label)] languages: \(supported.count)")
                    try VNImageRequestHandler(cgImage: image).perform([r])
                    let alternate = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                    print("Vision diagnostic [\(label)] output: \(alternate)")
                } catch { print("Vision diagnostic [\(label)] failed: \(String(reflecting: error))") }
            }
            throw error
        }
        try check(output.lowercased().contains("measure the voltage"), "Vision OCR recognized synthetic printed English")
        print("OCR result: \(output)")
    }
}
