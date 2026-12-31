import AVFoundation
import Foundation

enum CaptionSource: String, CaseIterable, Sendable {
    case system = "系统音频"
    case microphone = "麦克风"
    var symbol: String { self == .system ? "speaker.wave.2" : "mic" }
}

enum CaptionLanguage: String, CaseIterable, Sendable {
    case automatic, english, chinese

    var label: String {
        switch self {
        case .automatic: "自动识别"
        case .english: "英语 → 中文"
        case .chinese: "中文 → 英语"
        }
    }

    var directions: [Direction] {
        switch self {
        case .automatic: [.enToZh, .zhToEn]
        case .english: [.enToZh]
        case .chinese: [.zhToEn]
        }
    }
}

struct CaptionToken: Sendable {
    let text: String
    let start: Double
    let end: Double
    let confidence: Double?

    var latin: Bool {
        text.range(of: "[a-zA-Z]", options: .regularExpression) != nil &&
        text.range(of: #"\p{sc=Han}"#, options: .regularExpression) == nil
    }
}

struct SpeechCandidate: Sendable {
    let direction: Direction
    let text: String
    let final: Bool
    let start: Double
    let end: Double
    let confidence: Double?
    var tokens: [CaptionToken] = []

    var hasHan: Bool { text.range(of: #"\p{sc=Han}"#, options: .regularExpression) != nil }
    var usable: Bool { text.rangeOfCharacter(from: .letters) != nil }
    var translationDirection: Direction {
        guard direction == .zhToEn, usable else { return direction }
        guard hasHan else { return .enToZh }
        // An English frame around a Chinese name or term is still English.
        let words = text.split(whereSeparator: { !$0.isASCII || !$0.isLetter })
        guard words.count >= 2 else { return .zhToEn }
        let letters = text.filter(\.isLetter)
        let hanCount = letters.filter { !$0.isASCII }.count
        if words.count * 2 >= hanCount && letters.first?.isASCII == true && letters.last?.isASCII == true &&
            words.contains(where: { !$0.allSatisfy(\.isUppercase) }) { return .enToZh }
        let startsInEnglish = letters.first?.isASCII == true
        return words.count > (startsInEnglish ? hanCount : hanCount * 2) ? .enToZh : .zhToEn
    }
    var score: Double {
        // The Mandarin module can also transcribe English in Latin script.
        // Prefer the dedicated English module for Latin-only alternatives.
        let value = confidence ?? 0.5
        if direction == .zhToEn { return hasHan ? value : value - 0.3 }
        return value
    }

    func overlaps(_ other: Self) -> Bool {
        let shared = min(end, other.end) - max(start, other.start)
        return shared > 0 && shared >= 0.35 * min(end - start, other.end - other.start)
    }

    // Use Mandarin's code-switched transcript as the scaffold. Only replace
    // a Latin span with English words spoken at the same time. Never splice
    // an English phonetic guess over a Chinese phrase.
    func mixed(with english: Self) -> Self? {
        guard direction == .zhToEn, english.direction == .enToZh, hasHan,
              text.filter({ $0.isLetter && !$0.isASCII }).count >= 2,
              tokens.contains(where: \.latin), (confidence ?? 0.5) >= 0.45 else { return nil }
        let englishFrame = translationDirection == .enToZh
        var pieces = [String]()
        var index = 0
        while index < tokens.count {
            let first = tokens[index]
            index += 1
            guard first.latin else { pieces.append(first.text); continue }
            let start = index - 1
            while index < tokens.count, tokens[index].latin { index += 1 }
            let original = tokens[start..<index].map(\.text).joined().trimmingCharacters(in: .whitespaces)
            let last = tokens[index - 1]
            let aligned = english.tokens.filter {
                let middle = ($0.start + $0.end) / 2
                return middle >= first.start && middle < last.end && $0.latin
            }
            pieces.append(Self.englishSpan(original, aligned, englishFrame: englishFrame))
        }
        let joined = pieces.joined()
            .replacingOccurrences(of: #"(?<=\p{sc=Han})(?=[A-Za-z])|(?<=[A-Za-z])(?=\p{sc=Han})"#,
                                  with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(direction: translationDirection, text: joined, final: true,
                    start: start, end: end, confidence: confidence)
    }

    private static func englishSpan(_ original: String, _ aligned: [CaptionToken], englishFrame: Bool) -> String {
        guard !aligned.isEmpty, !original.filter(\.isLetter).allSatisfy(\.isUppercase) else { return original }
        let alternative = aligned.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if englishFrame && aligned.contains(where: { ($0.confidence ?? 0) >= 0.65 }) { return alternative }
        // A timing boundary can land inside the preceding or following Chinese
        // syllable. Compare short variants without those edge words and keep
        // only a close spelling match. Bound the character diff for long spans.
        let lhs = original.lowercased().filter(\.isLetter)
        let words = alternative.split(whereSeparator: \.isWhitespace)
        guard lhs.count >= 3, lhs.count <= 64, alternative.count <= 96 else { return original }
        var best = original, bestMatch = 0, bestScore = 0.0
        for candidate in [words[...], words.dropFirst(), words.dropLast(), words.dropFirst().dropLast()] {
            let value = candidate.joined(separator: " ")
            let rhs = value.lowercased().filter(\.isLetter)
            guard rhs.count >= 3 else { continue }
            let length = lhs.count + rhs.count
            let matched = length - lhs.difference(from: rhs).count
            let score = Double(matched) / Double(length)
            if score >= 0.6 && (matched > bestMatch || (matched == bestMatch && score > bestScore)) {
                best = value; bestMatch = matched; bestScore = score
            }
        }
        return best
    }
}

typealias CaptionSink = (String, Bool, Double, Direction, Double?) -> Void

/// One selector per physical input. Both local modules see identical audio.
/// Never submit a losing candidate to the translation queue.
@MainActor final class CaptionSelector {
    private let emit: CaptionSink
    private let adaptiveMic: Bool
    private var draft: SpeechCandidate?
    private var previewDelay: Task<Void, Never>?
    private var pending: SpeechCandidate?
    private var wait: Task<Void, Never>?
    private var committed: SpeechCandidate?
    private var stopped = false

    init(adaptiveMic: Bool = false, emit: @escaping CaptionSink) {
        self.adaptiveMic = adaptiveMic; self.emit = emit
    }

    func receive(_ item: SpeechCandidate) {
        guard !stopped, item.start.isFinite, item.end.isFinite, item.end > item.start else { return }
        if let committed {
            guard item.end > committed.end, !item.overlaps(committed) else { return }
        }
        if let pending {
            if item.overlaps(pending) {
                guard item.final, item.direction != pending.direction else { return }
                let winner = Self.choose(pending, item)
                commit(winner)
                return
            }
            guard item.start >= pending.start else { return }
            commit(pending)
        }
        if !item.final {
            guard item.usable else { return }
            // Volatile results don't normally carry confidence. A Han draft
            // takes precedence over speculative English phonetic matches.
            let fallback = item.direction == .zhToEn && !item.hasHan
            if fallback {
                // A distant English speaker may reach only the multilingual
                // recognizer. Wait for a phrase before showing its Latin draft.
                guard adaptiveMic, item.text.split(whereSeparator: \.isWhitespace).count >= 2 else { return }
                if let draft, draft.overlaps(item), draft.direction == .enToZh || draft.hasHan { return }
            }
            if item.direction == .zhToEn && item.hasHan {
                previewDelay?.cancel(); previewDelay = nil
            } else if let draft, draft.overlaps(item) {
                guard draft.direction == .enToZh || !draft.hasHan else { return }
            } else {
                // English dictation often guesses a word just before Mandarin
                // supplies its first character. Wait once, keeping the latest draft.
                previewDelay?.cancel()
                previewDelay = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
                    // Partial English hypotheses can be phonetic guesses
                    // even after several updates. Han evidence cancels this
                    // wait immediately, and longer phrases skip it entirely.
                    if let first = self?.draft, first.direction == .enToZh,
                       first.text.split(whereSeparator: \.isWhitespace).count <= 3 {
                        do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                    }
                    guard let self, let draft = self.draft else { return }
                    self.previewDelay = nil
                    self.emit(draft.text, false, draft.end, draft.translationDirection, nil)
                }
            }
            draft = item
            if previewDelay == nil { emit(item.text, false, item.end, item.translationDirection, nil) }
            return
        }
        guard !item.text.isEmpty else {
            if draft?.direction == item.direction {
                previewDelay?.cancel(); previewDelay = nil
                draft = nil
                emit("", false, item.end, item.direction, nil)
            }
            return
        }
        pending = item
        // The two speech modules finalize at different times. Bound the wait
        // so silence from one recognizer never stalls the other.
        let grace = adaptiveMic ? 350 : 650
        wait = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(grace)) } catch { return }
            guard let self, !self.stopped, let value = self.pending else { return }
            self.commit(value)
        }
    }

    static func choose(_ a: SpeechCandidate, _ b: SpeechCandidate) -> SpeechCandidate {
        if a.text.isEmpty { return b }
        if b.text.isEmpty { return a }
        if a.usable != b.usable { return a.usable ? a : b }
        if let mixed = a.mixed(with: b) ?? b.mixed(with: a) { return mixed }
        if a.score == b.score { return a.hasHan ? a : b }
        return a.score > b.score ? a : b
    }

    private func commit(_ item: SpeechCandidate) {
        previewDelay?.cancel(); previewDelay = nil
        wait?.cancel(); wait = nil
        pending = nil; draft = nil
        committed = item
        emit(item.text, true, item.end, item.translationDirection, item.confidence)
    }

    func stop() {
        stopped = true
        previewDelay?.cancel(); previewDelay = nil
        wait?.cancel(); wait = nil
        draft = nil; pending = nil; committed = nil
    }
}

/// An immutable fan-out shared by a single capture callback and the silent tests.
struct CaptionFeed: Sendable {
    let inputs: [SpeechInput]
    func send(_ buffer: AVAudioPCMBuffer) { for input in inputs { input.send(buffer) } }
    func setMuted(_ muted: Bool) { for input in inputs { input.setMuted(muted) } }
    func finish() { for input in inputs { input.finish() } }
    var dropped: Int { inputs.reduce(0) { $0 + $1.dropCount } }
}

@MainActor final class CaptionLane {
    private var lanes = [SpeechLane]()
    private var selector: CaptionSelector?
    var names: [String] { lanes.map(\.recognizerName) }
    var dropped: Int { lanes.reduce(0) { $0 + $1.dropped } }

    func prepare(language: CaptionLanguage, engine: Engine, allowDownload: Bool = true, adaptiveMic: Bool = false,
                 onResult: @escaping CaptionSink, onError: @escaping (String) -> Void) async throws -> CaptionFeed {
        var inputs = [SpeechInput]()
        let automatic = language == .automatic
        let selector = automatic ? CaptionSelector(adaptiveMic: adaptiveMic, emit: onResult) : nil
        self.selector = selector
        do {
            for direction in language.directions {
                try Task.checkCancellation()
                let lane = SpeechLane()
                lanes.append(lane)
                let feed = try await lane.prepareResults(direction: direction, hints: engine.speechHints(for: direction),
                    allowDownload: allowDownload, confidence: automatic, adaptiveMic: adaptiveMic, onResult: { item in
                        if let selector { selector.receive(item) }
                        else { onResult(item.text, item.final, item.end, item.direction, item.confidence) }
                    }, onError: onError)
                inputs.append(feed)
            }
            return CaptionFeed(inputs: inputs)
        } catch {
            await stop()
            throw error
        }
    }

    func stop() async {
        selector?.stop(); selector = nil
        for lane in lanes { await lane.stop() }
        lanes.removeAll()
    }
}
