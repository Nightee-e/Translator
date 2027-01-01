import Foundation
import Darwin

/// A short bounded window of the same mono samples already sent to Apple.
/// Only attached to one recognizer in each automatic lane. Never writes PCM.
final class CaptionWindow: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [Int16]()
    var gap: (@Sendable (Double, Double) -> Void)?
    private var origin = 0.0
    private var rate = 0.0
    private var closed = false

    func append(_ pcm: UnsafePointer<Int16>, count: Int, rate: Double, start: Double) {
        guard count > 0, rate.isFinite, rate >= 8000, rate <= 96000, start.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        if self.rate != rate || abs(start - origin - Double(samples.count)/rate) > 0.02 {
            self.rate = rate
            samples.removeAll(keepingCapacity: true)
            origin = start
        }
        samples.append(contentsOf: UnsafeBufferPointer(start: pcm, count: count))
        if samples.count > Int(rate * 19) {
            let trim = samples.count - Int(rate * 18)
            samples.removeFirst(trim)
            origin += Double(trim)/rate
        }
    }

    func clip(from start: Double, to end: Double) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard !closed, start.isFinite, end.isFinite, rate > 0, end > start, start >= origin - 0.01,
              end - start <= 14, start < origin + Double(samples.count)/rate else { return nil }
        let lo = max(0, Int((start-origin)*rate))
        let hi = min(samples.count, Int((end-origin)*rate))
        let n = min(224000, Int(Double(hi-lo)*16000/rate))
        guard n >= 4000 else { return nil }
        if rate == 16000 {
            return samples.withUnsafeBufferPointer { Data(bytes: $0.baseAddress! + lo, count: n * 2) }
        }
        // Only the auxiliary copy changes rate. The original stream and its
        // timing remain under SpeechAnalyzer's control.
        var result = [Int16](repeating: 0, count: n)
        for i in result.indices {
            let p = Double(i)*rate/16000
            let j = min(hi-1,lo+Int(p)), frac = p - floor(p)
            result[i] = Int16(Double(samples[j])*(1-frac) + Double(samples[min(hi-1,j+1)])*frac)
        }
        return result.withUnsafeBytes { Data($0) }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        closed = true
        samples.removeAll()
    }
}

/// One resident, network-denied MLX process shared by the two audio lanes.
/// No helper is started for text input, pinned-language captions or a missing model.
private final class LocalDecoder: @unchecked Sendable {
    @MainActor private static weak var current: LocalDecoder?
    private let process = Process()
    private let queue = DispatchQueue(label: "Translator.CaptionASR", qos: .userInitiated)
    private let input = Pipe(), output = Pipe()
    private let capacity = DispatchSemaphore(value: 3)
    private let state = NSLock()
    private var ended = false
    let name: String

    @MainActor static func acquire() -> LocalDecoder? {
        guard #available(macOS 26.2, *) else { return nil }
        if let current, current.process.isRunning { return current }
        guard let decoder = try? LocalDecoder() else { return nil }
        current = decoder
        return decoder
    }

    private init() throws {
        let fm = FileManager.default
        let app = Bundle.main.bundleURL
        let packaged = app.pathExtension == "app"
        let root = packaged ? app.appendingPathComponent("Contents") :
            app.appendingPathComponent("CaptionASR")
        let helper = root.appendingPathComponent("Helpers/CaptionASR")
        var folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Translator/ASR")
        #if CAPTION_BENCH
        if let path = ProcessInfo.processInfo.environment["TRANSLATOR_BENCH_MODEL"] {
            folder = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        let weights = folder.appendingPathComponent("model.safetensors")
        let size = try weights.resourceValues(forKeys: [.fileSizeKey]).fileSize
        switch size {
        case 708236945: name = "Qwen3-ASR 0.6B"
        case 1603081617: name = "Qwen3-ASR 1.7B"
        default: throw CocoaError(.fileReadCorruptFile)
        }
        guard fm.isExecutableFile(atPath: helper.path), fm.isReadableFile(atPath: folder.appendingPathComponent("tokens.bin").path)
        else { throw CocoaError(.fileNoSuchFile) }
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // File-only test runners already have the same sandbox. macOS does
        // not allow applying a second sandbox to an already confined process.
        #if CAPTION_BENCH
        process.executableURL = helper
        process.arguments = [folder.path]
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", "(version 1)(allow default)(deny network*)", helper.path, folder.path]
        #endif
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    deinit { if process.isRunning { process.terminate() } }

    private func read(_ length: Int) throws -> Data {
        var bytes = Data()
        while bytes.count < length {
            guard let part = try output.fileHandleForReading.read(upToCount: length-bytes.count),
                  !part.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            bytes.append(part)
        }
        return bytes
    }

    func submit(_ audio: Data, completion: @escaping @MainActor (String?) -> Void) {
        guard capacity.wait(timeout: .now()) == .success else {
            Task { @MainActor in completion(nil) }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.capacity.signal() }
            var text: String?
            if !self.state.withLock({ self.ended }), self.process.isRunning {
                let timeout = DispatchWorkItem { [weak self] in self?.shutdown() }
                DispatchQueue.global().asyncAfter(deadline: .now()+5, execute: timeout)
                defer { timeout.cancel() }
                do {
                    var count = UInt32(audio.count/2).littleEndian
                    var data = withUnsafeBytes(of: &count) { Data($0) }
                    data.append(audio)
                    try self.input.fileHandleForWriting.write(contentsOf: data)
                    let n = try self.read(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
                    guard n <= 8192 else { throw CocoaError(.fileReadCorruptFile) }
                    if n > 0 { text = String(data: try self.read(n), encoding: .utf8) }
                } catch { self.shutdown() }
            }
            Task { @MainActor [text] in completion(text) }
        }
    }
    private func shutdown() {
        state.withLock {
            if !ended && process.isRunning { process.terminate() }
            ended = true
        }
    }
}

/// Speculate at an acoustic gap, or on the first final if speech is continuous.
/// Only Apple results can establish an endpoint. Drafts never wait for the GPU.
@MainActor final class CaptionReview {
    let window = CaptionWindow()
    private let decoder: LocalDecoder
    private let terms: CaptionTerms
    private let emit: CaptionSink
    private var closed = false
    private var previousEnd = 0.0
    private var pending = [Check]()
    private var waiting: Check?
    var name: String { decoder.name }
    var onReady: (() -> Void)?
    private(set) var checks = 0
    private(set) var revisions = 0
    private(set) var expired = 0

    private final class Check {
        let first: SpeechCandidate
        var apple: SpeechCandidate?
        var result: String?
        var done = false
        var timeout: Task<Void,Never>?
        init(_ first: SpeechCandidate) { self.first = first }
        func matches(_ item: SpeechCandidate) -> Bool {
            first.overlaps(item) && abs(first.start - item.start) <= 0.62 &&
                abs(first.end - item.end) <= 0.55
        }
    }

    init?(engine: Engine, emit: @escaping CaptionSink) {
        guard let decoder = LocalDecoder.acquire() else { return nil }
        self.decoder = decoder
        terms = CaptionTerms(professional: engine.professional, custom: engine.terms)
        self.emit = emit
        window.gap = { [weak self] start, end in
            Task { @MainActor in
                self?.prime(SpeechCandidate(direction: .zhToEn, text: "", final: true,
                    start: start, end: end, confidence: nil))
            }
        }
    }

    func prime(_ item: SpeechCandidate) {
        guard !closed, item.final, item.end > previousEnd + 0.20, item.end - item.start >= 0.32,
              !pending.contains(where: { $0.matches(item) }) else { return }
        // A short phonetic fragment cannot supplant an already-running check.
        if item.direction == .enToZh && (item.confidence ?? 0) < 0.42 &&
            pending.contains(where: { $0.first.overlaps(item) }) { return }
        let start = max(previousEnd, item.start - 0.32)
        guard let clip = window.clip(from: start, to: item.end + 0.32) else { return }
        let check = Check(item)
        pending.append(check)
        if pending.count > 3 { pending.removeFirst() }
        decoder.submit(clip) { [weak self, weak check] text in
            guard let self, !self.closed, let check else { return }
            check.result = text
            check.done = true
            if self.waiting === check { self.resolve() }
            else if text != nil { self.onReady?() }
        }
    }

    func corroborates(_ item: SpeechCandidate) -> Bool {
        guard let text = pending.last(where: { $0.matches(item) })?.result else { return false }
        let a = item.text.lowercased().filter(\.isLetter)
        let b = text.lowercased().filter(\.isLetter)
        guard a.count >= 4, a.count <= 240, b.count <= 240 else { return false }
        return a.difference(from: b).count * 5 <= (a.count + b.count)
    }

    func commit(_ item: SpeechCandidate) {
        guard !closed else { return }
        if waiting != nil { resolve() }
        prime(item)
        previousEnd = item.end
        let hit = pending.last { $0.matches(item) }
        pending.removeAll { $0.first.end <= item.end + 0.55 }
        guard let check = hit else {
            emit(item.text,true,item.end,item.translationDirection,item.confidence)
            return
        }
        check.apple = item
        waiting = check
        if check.done { resolve(); return }
        let mixed = item.hasHan && item.text.contains(where: { $0.isASCII && $0.isLetter })
        let grace = mixed ? 400 : (item.hasHan ? 105 : 180)
        check.timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(grace)) } catch { return }
            self?.resolve()
        }
    }

    private func resolve() {
        guard !closed, let check = waiting, let apple = check.apple else { return }
        waiting = nil
        check.timeout?.cancel()
        if !check.done { expired += 1 }
        if check.result != nil { checks += 1 }
        let result = terms.choose(apple, check.result)
        if result.text != apple.text { revisions += 1 }
        emit(result.text, true, apple.end, result.translationDirection, apple.confidence)
    }

    func stop() {
        closed = true
        onReady = nil
        window.stop()
        waiting?.timeout?.cancel()
        waiting = nil
        pending.removeAll()
    }
}

/// Prefer a complete phrase over splicing independently decoded tokens. Protect
/// explicit numbers, abbreviations and terms which another pass might erase.
struct CaptionTerms {
    private let professional: Bool
    private let dictionary: [Terminology]
    private let english: Terminology?

    init(professional: Bool, custom: String) {
        self.professional = professional
        english = professional ? try? Terminology(direction: .enToZh, custom: parseTerms(custom, direction: .enToZh)) : nil
        let chinese = professional ? try? Terminology(direction: .zhToEn, custom: parseTerms(custom, direction: .zhToEn)) : nil
        dictionary = [english, chinese].compactMap { $0 }
    }

    private func known(_ s: String) -> Set<String> {
        Set(dictionary.flatMap { $0.plan(s).hits.map { $0.target.lowercased() } })
    }

    private func words(_ text: String) -> [String] {
        text.split { !$0.isASCII || !$0.isLetter }.map(String.init)
    }

    /// A partial second hypothesis may consist of just the spoken English
    /// term. Only transfer a unique, acoustically similar span. Do not fill
    /// in missing words from the glossary without audio evidence.
    private func repair(_ apple: SpeechCandidate, using raw: String) -> SpeechCandidate? {
        guard apple.hasHan, let english else { return nil }
        let matches = english.plan(raw).hits
        guard matches.count == 1, let match = matches.first else { return nil }
        let term = (raw as NSString).substring(with: match.range)
        let target = term.lowercased().filter(\.isLetter)
        guard (7...72).contains(target.count), words(term).count >= 2 else { return nil }
        let context = apple.text.filter { $0.isLetter && !$0.isASCII }
        let sameContext = context.count >= 4 && context == raw.filter { $0.isLetter && !$0.isASCII }
        let source = apple.text as NSString
        let spans = Self.latinRuns.matches(in: apple.text, range: NSRange(location: 0, length: source.length))
        let candidates = spans.filter { run in
            let span = source.substring(with: run.range)
            let observed = span.lowercased().filter(\.isLetter)
            guard (4...72).contains(observed.count), observed != target,
                  !words(span).contains(where: { $0.count >= 2 && $0.allSatisfy(\.isUppercase) }),
                  english.plan(span).hits.isEmpty else { return false }
            let shared = observed.count + target.count - observed.difference(from: target).count
            // Lower the spelling threshold only if both Mandarin frames
            // agree and both have one distinct English expression.
            let supported = sameContext && spans.count == 1 && words(raw) == words(term)
            let anchors = words(span.lowercased())
            if !Set(anchors).isDisjoint(with: ["no", "not", "never", "without"]) { return false }
            if anchors.count > words(term).count + 1 { return false }
            let threshold = supported && !anchors.contains(words(term.lowercased()).first ?? "") ? 46 : 76
            if shared * 100 >= threshold * (observed.count + target.count) { return true }
            return observed.count >= 5 && target.hasPrefix(observed) &&
                words(span).count == 1 && words(term).first?.lowercased() == observed
        }
        guard candidates.count == 1, let range = candidates.first?.range else { return nil }
        let changed = Self.spaced(source.replacingCharacters(in: range, with: term))
        let fixed = SpeechCandidate(direction: .zhToEn, text: changed, final: true,
                                    start: apple.start, end: apple.end, confidence: apple.confidence)
        return fixed.translationDirection == apple.translationDirection ? fixed : nil
    }

    private static func spaced(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #"(?<=\p{sc=Han})(?=[A-Za-z])|(?<=[A-Za-z])(?=\p{sc=Han})"#,
            with: " ", options: .regularExpression)
    }

    private static let latinRuns = try! NSRegularExpression(pattern: #"[a-zA-Z]+(?:[ -]+[a-zA-Z]+)*"#)
    private static let acronym = try! NSRegularExpression(pattern: #"(?<![a-zA-Z])(?:[A-Z]\.){2,5}[A-Z](?![a-zA-Z])"#)

    func choose(_ apple: SpeechCandidate, _ proposed: String?) -> SpeechCandidate {
        guard let proposed, proposed.utf8.count < 1800, apple.text.utf8.count < 1800 else { return apple }
        var raw = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("<|"), !raw.contains("\u{fffd}") else { return apple }
        for match in Self.acronym.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).reversed() {
            guard let r = Range(match.range, in: raw) else { continue }
            raw.replaceSubrange(r, with: raw[r].filter { $0 != "." })
        }
        if let repaired = repair(apple, using: raw) { return repaired }
        let original = apple.text
        let lhs = original.lowercased().filter { $0.isLetter || $0.isNumber }
        let rhs = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        guard lhs.count >= 2, rhs.count >= 2, lhs.count <= 300, rhs.count <= 300, rhs.count <= lhs.count*2+6, rhs.count*2 >= lhs.count else { return apple }
        let a = words(original), b = words(raw)
        let old = Set(a.map { $0.lowercased() }), new = Set(b.map { $0.lowercased() })
        if lhs == rhs && a == b { return apple }
        let numbers: (String) -> [Substring] = { $0.split(whereSeparator: { !$0.isASCII || !$0.isNumber }) }
        guard numbers(original) == numbers(raw) else { return apple }
        let abbrev = a.filter { (2...6).contains($0.count) && $0.allSatisfy(\.isUppercase) }
        guard abbrev.allSatisfy({ rhs.contains($0.lowercased()) }) else { return apple }
        let reference = known(original), found = known(raw)
        guard reference.isSubset(of: found) else { return apple }
        let gainsTerm = !found.subtracting(reference).isEmpty
        let common = lhs.count + rhs.count - lhs.difference(from: rhs).count
        let similarity = Double(common) / Double(lhs.count+rhs.count)
        guard similarity >= (gainsTerm ? 0.42 : 0.54) else { return apple }
        let formatted = Self.spaced(raw)
        let reviewed = professional ? SpokenTerms.shared.corrected(formatted) : formatted
        let result = SpeechCandidate(direction: .zhToEn, text: reviewed, final: true,
                                     start: apple.start, end: apple.end, confidence: apple.confidence)
        guard result.translationDirection == apple.translationDirection else { return apple }
        if apple.hasHan {
            guard result.hasHan, b.count >= a.count else { return apple }
            // A complete, known term or a strong shared prefix is better
            // evidence than an unsupported substitution of a confident word.
            if !gainsTerm && b.count == a.count && !old.isSubset(of: new) &&
                (apple.confidence ?? 0) >= 0.93 {
                let added = new.subtracting(old)
                guard added.count == 1, let word = added.first,
                      old.subtracting(new).contains(where: { $0.commonPrefix(with: word).count >= 3 })
                else { return apple }
            }
        } else {
            guard !result.hasHan, b.count+1 >= a.count else { return apple }
        }
        return result
    }
}
