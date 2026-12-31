import Foundation
import Security
import Translation
import Combine

enum Keychain {
    private static var base: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.personal.translator.qwen",
        kSecAttrAccount as String: "api-key"
    ] }
    static func read() -> String {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func save(_ key: String) throws {
        if key.isEmpty {
            let status = SecItemDelete(base as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw CoreError.message("Keychain 删除失败：\(status)") }
            return
        }
        let data = Data(key.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base; item[kSecValueData as String] = data
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw CoreError.message("Keychain 写入失败：\(added)") }
        } else if status != errSecSuccess { throw CoreError.message("Keychain 更新失败：\(status)") }
    }
}
struct TranslationResult: Sendable {
    let text: String
    let provider: String
    var displayProvider: String { provider.replacingOccurrences(of: "（离线模式）", with: "") }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
// Accept in-memory substitutes for preferences, credentials, and transport in
// integration tests. Production remains UserDefaults, Keychain and ephemeral HTTPS.
protocol TranslationPreferences: AnyObject {
    func string(forKey key: String) -> String?
    func bool(forKey key: String) -> Bool
    func object(forKey key: String) -> Any?
    func data(forKey key: String) -> Data?
    func set(_ value: Any?, forKey key: String)
}
extension UserDefaults: TranslationPreferences {}

extension Direction {
    var appleSource: Locale.Language { Locale.Language(identifier: sourceLocale) }
    var appleTarget: Locale.Language { Locale.Language(identifier: targetLocale) }
}

@MainActor final class Engine: ObservableObject {
    @Published var endpoint: String { didSet { defaults.set(endpoint, forKey: "endpoint") } }
    @Published var cloudEnabled: Bool { didSet { defaults.set(cloudEnabled, forKey: "cloud") } }
    @Published var dailyLimit: Double { didSet { defaults.set(dailyLimit, forKey: "limit") } }
    @Published var inputRate: Double { didSet { defaults.set(inputRate, forKey: "inputRate") } }
    @Published var outputRate: Double { didSet { defaults.set(outputRate, forKey: "outputRate") } }
    @Published var professional: Bool { didSet { defaults.set(professional, forKey: "professional") } }
    @Published var terms: String { didSet { defaults.set(terms, forKey: "terms") } }
    @Published private(set) var usage: Usage
    @Published private(set) var hasKey = false
    @Published var keyDraft = ""
    @Published var settingsFeedback = ""
    private let defaults: TranslationPreferences
    private let readCredential: () -> String
    private let writeCredential: (String) throws -> Void
    private let transport: (URLRequest) async throws -> (Data, URLResponse)
    private let offline: (String, Direction, TermPlan?) async throws -> TranslationResult
    private var matchers: [Direction: (String, Terminology)] = [:]
    private var ledger: Ledger
    private var cache = BoundedCache<CacheKey, TranslationResult>(capacity: 128)
    convenience init() {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        self.init(defaults: UserDefaults.standard, readCredential: Keychain.read,
                  writeCredential: Keychain.save,
                  transport: { try await session.data(for: $0) },
                  offline: Self.translateLocal)
    }
    init(defaults: TranslationPreferences, readCredential: @escaping () -> String,
         writeCredential: @escaping (String) throws -> Void,
         transport: @escaping (URLRequest) async throws -> (Data, URLResponse),
         offline: @escaping (String, Direction, TermPlan?) async throws -> TranslationResult) {
        self.defaults = defaults; self.readCredential = readCredential
        self.writeCredential = writeCredential; self.transport = transport; self.offline = offline
        endpoint = defaults.string(forKey: "endpoint") ?? "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        cloudEnabled = defaults.bool(forKey: "cloud")
        dailyLimit = defaults.object(forKey: "limit") as? Double ?? 1
        inputRate = defaults.object(forKey: "inputRate") as? Double ?? 0.7
        outputRate = defaults.object(forKey: "outputRate") as? Double ?? 1.95
        professional = defaults.object(forKey: "professional") as? Bool ?? true
        terms = defaults.string(forKey: "terms") ?? "working electrode=工作电极\nreference electrode=参比电极\ncounter electrode=对电极\nimpedance=阻抗"
        var l = defaults.data(forKey: "usage").flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } ?? Ledger(day: Ledger.dayKey())
        l.roll(); ledger = l; usage = l.usage
        hasKey = !readCredential().isEmpty
    }
    func speechHints(for direction: Direction) -> [String] {
        guard professional else { return [] }
        var seen = Set<String>()
        let entries = parseTerms(terms, direction: direction) + parseTerms(Terminology.builtIn, direction: direction)
        var hints: [String] = []
        for item in entries where item.source.count <= 64 {
            if seen.insert(item.source.lowercased()).inserted { hints.append(item.source) }
            if hints.count == 100 { break }
        }
        return hints
    }
    func saveKey(_ value: String) throws { try writeCredential(value); hasKey = !value.isEmpty }
    private func persist() {
        usage = ledger.usage
        if let d = try? JSONEncoder().encode(ledger) { defaults.set(d, forKey: "usage") }
    }
    func refreshDay() { ledger.roll(); persist() }
    private func validated(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 24_000 else { throw CoreError.message("请输入非空文本（每段最多 24 KB）。") }
        try Task.checkCancellation()
        return text
    }

    // Deliberately bypass credentials, cloud caches, the usage ledger and
    // network transport. Transient edits never populate the shared cache.
    func preview(_ raw: String, direction: Direction, spoken: Bool) async throws -> TranslationResult {
        let text = try validated(raw)
        return try await local(text, direction: direction, spoken: spoken, termText: terms,
                               enhance: professional, reason: nil)
    }

    func translate(_ raw: String, direction: Direction, spoken: Bool = false) async throws -> TranslationResult {
        let text = try validated(raw)
        refreshDay()
        let termText = terms, enhance = professional
        let glossary = parseTerms(termText, direction: direction)
        let key = CacheKey(text: text, direction: direction, provider: "qwen-mt-flash|" + endpoint, terms: glossary)
        var reason = "离线模式"
        if cloudEnabled && hasKey {
            if let cached = cache.get(key) { return TranslationResult(text: cached.text, provider: "Qwen · 缓存") }
            do {
                let result = try await cloud(text, direction: direction, glossary: glossary)
                cache.set(key, result); return result
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); reason = error.localizedDescription }
        } else if cloudEnabled { reason = "尚未保存 API Key" }
        return try await local(text, direction: direction, spoken: spoken, termText: termText,
                               enhance: enhance, reason: reason)
    }

    private func local(_ text: String, direction: Direction, spoken: Bool, termText: String,
                       enhance: Bool, reason: String?) async throws -> TranslationResult {
        let glossary = enhance ? parseTerms(termText, direction: direction) : []
        try Task.checkCancellation()
        let hasChinese = direction == .zhToEn || text.range(of: #"\p{sc=Han}"#, options: .regularExpression) != nil
        let localText = spoken && enhance && hasChinese ? SpokenTerms.shared.corrected(text) : text
        let correction = localText == text ? "" : " · 同音校对"
        let offlineKey = CacheKey(text: localText, direction: direction, provider: enhance ? "apple-terms" : "apple", terms: enhance ? glossary : [])
        if let reason, let cached = cache.get(offlineKey) {
            return TranslationResult(text: cached.text, provider: "\(cached.provider)\(correction) · 缓存（\(reason)）")
        }
        do {
            var plan: TermPlan?
            if enhance {
                if matchers[direction]?.0 != termText {
                    matchers[direction] = (termText, try Terminology(direction: direction, custom: glossary))
                }
                plan = matchers[direction]?.1.plan(localText)
            }
            let result: TranslationResult
            if let exact = plan?.exact {
                result = TranslationResult(text: exact, provider: "本地专业词典")
            } else {
                result = try await offline(localText, direction, plan)
            }
            try Task.checkCancellation()
            if let reason {
                cache.set(offlineKey, result)
                return TranslationResult(text: result.text, provider: "\(result.provider)\(correction)（\(reason)）")
            }
            return TranslationResult(text: result.text, provider: result.provider + correction)
        } catch { try Task.checkCancellation(); throw CoreError.message("\(reason ?? "离线预览")；本地翻译不可用：\(error.localizedDescription)") }
    }

    static func translateLocal(_ text: String, _ direction: Direction, _ plan: TermPlan?) async throws -> TranslationResult {
        if let plan, !plan.hits.isEmpty {
            try await requireAppleAssets(direction)
            let session = TranslationSession(installedSource: direction.appleSource, target: direction.appleTarget)
            // Preserve natural articles, word order and inflections if Apple's
            // unmodified English sentence already contains every required term.
            var natural: String?
            if direction == .zhToEn && text.utf8.count <= 1200 {
                natural = try? await session.translate(text).targetText
                try Task.checkCancellation()
                if let natural, natural != text, let verified = plan.verified(natural) {
                    return TranslationResult(text: verified, provider: "Apple 离线 · 专业")
                }
            }
            do {
                let candidate: String?
                if #available(macOS 26.4, *) {
                    candidate = try await session.translate(plan.attributed()).targetText
                } else {
                    let marked = plan.marked()
                    candidate = marked.restore(try await session.translate(marked.text).targetText)
                }
                try Task.checkCancellation()
                if let candidate, let checked = plan.verified(candidate) {
                    return TranslationResult(text: checked, provider: "Apple 离线 · 专业")
                }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
            if let natural, !natural.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return TranslationResult(text: natural, provider: "Apple 离线 · 术语未保留")
            }
            return TranslationResult(text: try await appleTranslate(text, direction), provider: "Apple 离线 · 术语未保留")
        }
        return TranslationResult(text: try await appleTranslate(text, direction), provider: "Apple 离线")
    }
    static func requireAppleAssets(_ direction: Direction) async throws {
        let state = await LanguageAvailability().status(from: direction.appleSource, to: direction.appleTarget)
        try Task.checkCancellation()
        switch state {
        case .installed: return
        case .supported:
            throw CoreError.message("\(direction.rawValue) 离线语言包尚未就绪，请在设置中下载或稍后重试。")
        case .unsupported:
            throw CoreError.message("当前系统不支持 \(direction.rawValue) 离线翻译。")
        @unknown default:
            throw CoreError.message("无法确认 \(direction.rawValue) 离线语言包状态。")
        }
    }
    static func appleTranslate(_ text: String, _ direction: Direction) async throws -> String {
        try await requireAppleAssets(direction)
        let local = TranslationSession(installedSource: direction.appleSource, target: direction.appleTarget)
        let result = try await local.translate(text).targetText
        try Task.checkCancellation()
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CoreError.message("Apple 离线翻译返回空译文。")
        }
        return result
    }
    private func cloud(_ text: String, direction: Direction, glossary: [Term]) async throws -> TranslationResult {
        let url = try QwenRequest.endpoint(endpoint)
        let secret = readCredential()
        guard !secret.isEmpty else { throw CoreError.message("Keychain 中没有 API Key") }
        let rates = Rates(input: inputRate, output: outputRate)
        guard inputRate.isFinite, outputRate.isFinite, inputRate > 0, outputRate > 0 else { throw CoreError.message("费用单价无效") }
        let maxTokens = min(8192, max(128, text.utf8.count * 2))
        let body = try QwenRequest.body(text: text, direction: direction, terms: glossary, maxTokens: maxTokens)
        let reserved = rates.cost(input: body.count + 128, output: maxTokens)
        guard ledger.reserve(reserved, limit: dailyLimit) else { throw CoreError.message("达到每日估算预算") }
        let dispatchDay = ledger.day; persist()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.timeoutInterval = 25; request.httpBody = body
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CoreError.message("百炼请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        let decoded = try JSONDecoder().decode(QwenRequest.Response.self, from: data)
        if ledger.day == dispatchDay, let u = decoded.usage {
            ledger.settle(reserved, input: u.prompt_tokens, output: u.completion_tokens, rates: rates); persist()
        }
        guard let value = decoded.choices.first?.message.content, !value.isEmpty else { throw CoreError.message("API 返回空译文") }
        try Task.checkCancellation()
        return TranslationResult(text: value, provider: "Qwen-MT-Flash")
    }
}
