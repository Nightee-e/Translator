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
    var usable: Bool { text.rangeOfCharacter(from: .alphanumerics) != nil }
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
            let timed = english.tokens.filter {
                let middle = ($0.start + $0.end) / 2
                return middle >= first.start - 0.26 && middle < last.end + 0.18 && $0.latin
            }
            let aligned = timed.filter {
                let middle = ($0.start + $0.end) / 2
                return middle >= first.start && middle < last.end
            }
            let originalScore = tokens[start..<index].compactMap(\.confidence).min() ?? 0
            if !englishFrame, originalScore >= 0.90, !aligned.isEmpty,
               aligned.allSatisfy({ ($0.confidence ?? 0) < 0.45 }) {
                pieces.append(original)
            } else if englishFrame, aligned.contains(where: { ($0.confidence ?? 0) >= 0.65 }) {
                pieces.append(Self.phrase(aligned))
            } else {
                pieces.append(Self.englishSpan(original, timed))
            }
        }
        let joined = pieces.joined()
            .replacingOccurrences(of: #"(?<=\p{sc=Han})(?=[A-Za-z])|(?<=[A-Za-z])(?=\p{sc=Han})"#,
                                  with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(direction: translationDirection, text: joined, final: true,
                    start: start, end: end, confidence: confidence)
    }

    private static func phrase(_ words: [CaptionToken]) -> String {
        words.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
    }

    private static func englishSpan(_ original: String, _ aligned: [CaptionToken]) -> String {
        guard !aligned.isEmpty, !original.filter(\.isLetter).allSatisfy(\.isUppercase) else { return original }
        let lhs = original.lowercased().filter(\.isLetter)
        let alternative = phrase(aligned)
        guard lhs.count >= 3, lhs.count <= 80, alternative.count <= 130 else { return original }
        let words = alternative.split(whereSeparator: \.isWhitespace)
        // Limit edit alignment to a few variants at either time boundary.
        // Keep the full expression if a shorter guess would drop words.
        var best = original, bestScore = 0.0
        for left in 0...min(3, words.count) {
            for right in 0...min(3, words.count - left) {
                let candidate = words.dropFirst(left).dropLast(right).joined(separator: " ")
                let rhs = candidate.lowercased().filter(\.isLetter)
                guard rhs.count >= 3, rhs.count * 2 >= lhs.count, lhs.count * 2 >= rhs.count else { continue }
                let length = lhs.count + rhs.count
                let similarity = Double(length - lhs.difference(from: rhs).count) / Double(length)
                guard similarity >= (min(lhs.count, rhs.count) < 5 ? 0.65 : 0.60) else { continue }
                let coverage = similarity * Double(length) / (2 * Double(lhs.count))
                let score = (coverage * 0.72 + similarity * 0.28)
                    - 0.16 * max(0, Double(rhs.count) / Double(lhs.count) - 1)
                if score > bestScore { bestScore = score; best = candidate }
            }
        }
        return best
    }
}

typealias CaptionSink = (String, Bool, Double, Direction, Double?) -> Void

/// One arbiter per input. The multilingual transcript provides a time span,
/// which can encompass several shorter English dictation results.
@MainActor final class CaptionSelector {
    private let emit: CaptionSink
    private let review: CaptionReview?
    private var draft: SpeechCandidate?
    private var bilingualDraft: SpeechCandidate?
    private var stableHan = false
    private var lastGrowth = ContinuousClock.now
    private var previewDelay: Task<Void, Never>?
    private var english: [SpeechCandidate] = []
    private var bilingual: SpeechCandidate?
    private var wait: Task<Void, Never>?
    private var committed: SpeechCandidate?
    private var stopped = false

    init(review: CaptionReview? = nil, emit: @escaping CaptionSink) {
        self.review = review
        self.emit = emit
        review?.onReady = { [weak self] in self?.finishAgreement() }
    }

    private func finishAgreement() {
        guard !stopped, let review else { return }
        if let bilingual, bilingual.hasHan, english.isEmpty, review.corroborates(bilingual) { flush() }
        else if bilingual == nil, english.count == 1, let item = english.first,
                !tracking(item), review.corroborates(item) { flush() }
    }

    func receive(_ item: SpeechCandidate) {
        guard !stopped, item.start.isFinite, item.end.isFinite, item.end > item.start else { return }
        if let committed {
            // Volatile ranges sometimes start at the previous silence, well
            // before the first word. Only use word ranges to veto a final.
            guard item.end > committed.end else { return }
            if item.final && item.overlaps(committed) { return }
        }
        if !item.final {
            if item.usable { preview(item) }
            return
        }
        guard item.usable else { return }
        if item.direction == .zhToEn {
            if bilingual != nil { flush() }
            if let last = english.last, last.end <= item.start { flush() }
            bilingual = item
            bilingualDraft = nil
            stableHan = false
        } else {
            if let other = bilingual, !item.overlaps(other) {
                if item.end <= other.start { return }
                flush()
            }
            if let last = english.last {
                if last.overlaps(item) { return }
                // A final may arrive between two matching English fragments.
                // It supersedes the draft and still owns the covered interval.
                if bilingual != nil {
                    if english.count >= 8 { flush(); return }
                } else if !tracking(last) || english.count >= 8 {
                    flush()
                }
            }
            english.append(item)
        }
        review?.prime(item)
        if let other = bilingual, let last = english.last {
            // Allow a short window for a second English fragment, especially
            // when an embedded English expression occurs at the very end.
            if other.end > last.end + 0.70 {
                schedule(milliseconds: other.tokens.contains(where: \.latin) ? 360 : 190)
            } else {
                flush()
            }
        } else if let other = bilingual {
            schedule(milliseconds: other.hasHan ? 340 : 640)
        } else if english.count == 1 {
            // A short, low-confidence English fragment may arrive before
            // the multilingual module has produced even its first letter.
            let uncertain = (item.confidence ?? 0.5) < 0.55 && item.end - item.start < 1.2
            schedule(milliseconds: uncertain ? 770 : 470)
        }
        finishAgreement()
    }

    private func tracking(_ english: SpeechCandidate) -> Bool {
        guard let other = bilingualDraft, stableHan, other.overlaps(english) else { return false }
        // Weak phonetic guesses can finish while the Mandarin recognizer
        // holds a stable sentence waiting for its endpoint.
        return lastGrowth.duration(to: .now) < .milliseconds(english.score < 0.62 ? 2450 : 1220)
    }

    private func schedule(milliseconds: Int) {
        wait?.cancel()
        wait = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(9))
            var delay = milliseconds
            while true {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !self.stopped else { return }
                if self.bilingual == nil, let first = self.english.first,
                   self.tracking(first), ContinuousClock.now < deadline {
                    delay = 125
                    continue
                }
                self.flush()
                return
            }
        }
    }

    private func preview(_ item: SpeechCandidate) {
        if item.direction == .zhToEn {
            let last = bilingualDraft
            if item.end > (last?.end ?? 0) || item.text != last?.text { lastGrowth = .now }
            // Require shared Han evidence across revisions, not two
            // unrelated English sounds rendered as Chinese characters.
            if let last, last.overlaps(item), item.hasHan {
                let common = item.text.commonPrefix(with: last.text)
                stableHan = common.filter { $0.isLetter && !$0.isASCII }.count >= 2 &&
                    item.translationDirection == .zhToEn
            } else { stableHan = false }
            bilingualDraft = item
        }
        if let other = bilingual, other.overlaps(item) { return }
        if item.direction == .zhToEn && item.translationDirection == .zhToEn {
            previewDelay?.cancel(); previewDelay = nil
        } else if item.direction == .zhToEn {
            guard item.text.split(whereSeparator: \.isWhitespace).count >= 2 else { return }
            if let draft, draft.direction == .enToZh, draft.overlaps(item) { return }
        } else if let other = bilingualDraft, other.hasHan, other.overlaps(item),
                  other.translationDirection == .zhToEn { return }

        let first = draft?.overlaps(item) != true
        draft = item
        if first && item.translationDirection == .enToZh {
            previewDelay?.cancel()
            previewDelay = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
                if let first = self?.draft, first.direction == .enToZh,
                   first.text.split(whereSeparator: \.isWhitespace).count <= 3 {
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                }
                guard let self, let draft = self.draft else { return }
                self.previewDelay = nil
                self.emit(draft.text, false, draft.end, draft.translationDirection, nil)
            }
        }
        if previewDelay == nil { emit(item.text, false, item.end, item.translationDirection, nil) }
    }

    static func choose(_ a: SpeechCandidate, _ b: SpeechCandidate) -> SpeechCandidate {
        let zh = a.direction == .zhToEn ? a : b
        let en = a.direction == .enToZh ? a : b
        guard zh.usable else { return en }
        guard en.usable else { return zh }
        guard zh.hasHan else { return en }
        // The Mandarin recognizer sometimes spells an English opening in
        // Han characters. Keep a confident English reading of the full phrase.
        let han = zh.text.filter { !$0.isASCII && $0.isLetter }.count
        let words = zh.text.split { !$0.isASCII || !$0.isLetter }.count
        if words >= 2 * han && (en.confidence ?? 0.5) >= 0.65 &&
            en.end - en.start >= (zh.end - zh.start) * 0.7 &&
            (zh.text.first?.isASCII == false || han < 2) { return en }
        if let mixed = zh.mixed(with: en) { return mixed }
        if han >= 2 && (zh.confidence ?? 0.5) >= 0.5 && (en.confidence ?? 0) < 0.75 { return zh }
        return en.score > zh.score ? en : zh
    }

    private func flush() {
        wait?.cancel(); wait = nil
        // A single weak Latin guess from the Mandarin decoder after a
        // pause can be room noise. Never discard corroborated words, digits,
        // or the start of a multiword sentence on that account.
        let stray = english.isEmpty && bilingual.map { value in
            !value.hasHan && (value.confidence ?? 1) < 0.30 &&
                value.text.split(whereSeparator: \.isWhitespace).count == 1 &&
                value.text.contains(where: \.isLetter) && !value.text.contains(where: \.isNumber) &&
                (committed.map { value.start - $0.end > 0.8 } ?? false)
        } == true
        let winner: SpeechCandidate
        if let first = english.first, let last = english.last {
            let en = english.count == 1 ? first : SpeechCandidate(
                direction: .enToZh, text: english.map(\.text).joined(separator: " "), final: true,
                start: first.start, end: last.end,
                confidence: english.map { $0.confidence ?? 0.5 }.reduce(0, +) / Double(english.count),
                tokens: english.flatMap(\.tokens))
            winner = bilingual.map { Self.choose(en, $0) } ?? en
        } else if let bilingual { winner = bilingual }
        else { return }
        bilingual = nil
        english.removeAll(keepingCapacity: true)
        previewDelay?.cancel(); previewDelay = nil
        draft = nil
        if let other = bilingualDraft, other.end <= winner.end + 0.4 {
            bilingualDraft = nil; stableHan = false
        }
        if stray {
            emit("", false, winner.end, winner.translationDirection, nil)
            return
        }
        committed = winner
        if let review { review.commit(winner) }
        else { emit(winner.text, true, winner.end, winner.translationDirection, winner.confidence) }
    }

    func stop() {
        stopped = true
        review?.stop()
        previewDelay?.cancel(); previewDelay = nil
        wait?.cancel(); wait = nil
        draft = nil; bilingualDraft = nil; bilingual = nil; committed = nil
        english.removeAll()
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
    private(set) var review: CaptionReview?
    var names: [String] { lanes.map(\.recognizerName) + (review.map { [$0.name] } ?? []) }
    var dropped: Int { lanes.reduce(0) { $0 + $1.dropped } }

    func prepare(language: CaptionLanguage, engine: Engine, allowDownload: Bool = true, adaptiveMic: Bool = false,
                 onResult: @escaping CaptionSink, onError: @escaping (String) -> Void) async throws -> CaptionFeed {
        var inputs = [SpeechInput]()
        let automatic = language == .automatic
        review = automatic ? CaptionReview(engine: engine, emit: onResult) : nil
        let selector = automatic ? CaptionSelector(review: review, emit: onResult) : nil
        self.selector = selector
        do {
            for direction in language.directions {
                try Task.checkCancellation()
                let lane = SpeechLane()
                lanes.append(lane)
                let feed = try await lane.prepareResults(direction: direction, hints: engine.speechHints(for: direction),
                    allowDownload: allowDownload, confidence: automatic, adaptiveMic: adaptiveMic,
                    reviewWindow: direction == .zhToEn ? review?.window : nil, onResult: { item in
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
        selector?.stop(); selector = nil; review = nil
        for lane in lanes { await lane.stop() }
        lanes.removeAll()
    }
}
