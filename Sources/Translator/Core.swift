import Foundation

enum Direction: String, CaseIterable, Codable, Sendable {
    case enToZh = "英 → 中"
    case zhToEn = "中 → 英"
    var source: String { self == .enToZh ? "English" : "Chinese" }
    var target: String { self == .enToZh ? "Chinese" : "English" }
    var sourceLocale: String { self == .enToZh ? "en-US" : "zh-CN" }
    var targetLocale: String { self == .enToZh ? "zh-CN" : "en-US" }
}

// Only for the fixed diagnostic sentences. Never impose terminology on user text.
struct OfflineSample {
    let source: String
    private let expectedTerms: [String]

    init(_ direction: Direction) {
        switch direction {
        case .enToZh:
            source = "Measure the voltage across the working electrode."
            expectedTerms = ["工作电极", "电压"]
        case .zhToEn:
            source = "请测量工作电极两端的电压。"
            expectedTerms = ["working electrode", "voltage"]
        }
    }

    func validate(_ translation: String) throws -> String {
        let text = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.localizedCaseInsensitiveContains(source) else {
            throw CoreError.message("译文为空或包含完整原文。")
        }
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        let missing = expectedTerms.filter { !normalized.contains($0) }
        guard missing.isEmpty else {
            throw CoreError.message("请核对译文「\(text)」，未匹配到 \(missing.joined(separator: "、"))。")
        }
        return text
    }
}

struct Term: Codable, Hashable, Sendable {
    let source: String
    let target: String
}

struct Rates: Codable, Sendable {
    var input: Double = 0.7
    var output: Double = 1.95
    func cost(input inputTokens: Int, output outputTokens: Int) -> Double {
        Double(max(inputTokens, 0)) * input / 1_000_000 + Double(max(outputTokens, 0)) * output / 1_000_000
    }
}

struct Usage: Codable, Equatable, Sendable {
    var input = 0
    var output = 0
    var requests = 0
    var cost = 0.0
    var uncertain = 0.0
    var total: Double { cost + uncertain }
}

struct Ledger: Codable, Sendable {
    var day: String
    var usage = Usage()
    static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
    mutating func roll(_ date: Date = Date()) {
        let key = Self.dayKey(date)
        if key != day { self = Ledger(day: key) }
    }
    mutating func reserve(_ amount: Double, limit: Double) -> Bool {
        guard amount.isFinite, amount >= 0, limit.isFinite, limit >= 0,
              usage.total + amount <= limit else { return false }
        usage.uncertain += amount
        usage.requests += 1
        return true
    }
    mutating func settle(_ amount: Double, input: Int, output: Int, rates: Rates) {
        usage.uncertain = max(0, usage.uncertain - amount)
        usage.input += max(0,input)
        usage.output += max(0,output)
        usage.cost += rates.cost(input: input, output: output)
    }
}

struct CacheKey: Hashable {
    var text: String
    var direction: Direction
    var provider: String
    var terms: [Term]
}
struct BoundedCache<K: Hashable, V> {
    let capacity: Int
    private var data: [K: V] = [:]
    private var order: [K] = []
    init(capacity: Int) { self.capacity = max(0, capacity) }
    mutating func get(_ key: K) -> V? {
        guard let result = data[key] else { return nil }
        order.removeAll { $0 == key }; order.append(key)
        return result
    }
    mutating func set(_ key: K, _ value: V) {
        guard capacity > 0 else { return }
        order.removeAll { $0 == key }; order.append(key); data[key] = value
        while order.count > capacity { data.removeValue(forKey: order.removeFirst()) }
    }
}
enum CoreError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let s): return s } }
}
enum QwenRequest {
    static func body(text: String, direction: Direction, terms: [Term], maxTokens: Int) throws -> Data {
        var options: [String: Any] = ["source_lang": direction.source, "target_lang": direction.target]
        let applicable = terms.filter { text.localizedCaseInsensitiveContains($0.source) }.prefix(30)
        if !applicable.isEmpty { options["terms"] = applicable.map { ["source": $0.source, "target": $0.target] } }
        return try JSONSerialization.data(withJSONObject: [
            "model": "qwen-mt-flash",
            "messages": [["role": "user", "content": text]],
            "translation_options": options, "max_tokens": maxTokens, "stream": false
        ])
    }
    static func endpoint(_ raw: String) throws -> URL {
        guard let u = URL(string: raw), u.scheme == "https", let h = u.host?.lowercased(),
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              h == "dashscope.aliyuncs.com" || h == "dashscope-intl.aliyuncs.com" || h.hasSuffix(".maas.aliyuncs.com"),
              u.path.hasSuffix("/compatible-mode/v1/chat/completions")
        else { throw CoreError.message("仅接受百炼 HTTPS Chat Completions 地址。") }
        return u
    }
    struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        struct TokenUsage: Decodable { let prompt_tokens: Int; let completion_tokens: Int }
        let choices: [Choice]
        let usage: TokenUsage?
    }
}
struct FinalSegmentGate {
    private var lastEnd: Double = -.infinity
    func isNew(end: Double) -> Bool { end.isFinite && end > lastEnd }
    mutating func accept(text: String, final: Bool, end: Double) -> Bool {
        guard final, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isNew(end: end) else { return false }
        lastEnd = end; return true
    }
}
func parseTerms(_ raw: String, direction: Direction) -> [Term] {
    raw.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return direction == .enToZh ? Term(source: parts[0], target: parts[1]) : Term(source: parts[1], target: parts[0])
    }
}

struct WebRequest: Decodable { let text: String; let direction: Direction }
enum BridgeParseResult {
    case incomplete
    case rejection(Int, String)
    case request(WebRequest)
}
enum BridgeRequestParser {
    static func parse(_ data: Data, token: String, expectedHost: String = "127.0.0.1:18765") -> BridgeParseResult {
        if data.count > 65_536 { return .rejection(413, "请求过大") }
        guard !token.isEmpty else { return .rejection(403, "未授权") }
        guard let boundary = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > 8192 ? .rejection(400, "请求头过大") : .incomplete
        }
        guard boundary.lowerBound <= 8192,
              let header = String(data: data[..<boundary.lowerBound], encoding: .utf8) else { return .rejection(400, "非法请求") }
        let rows = header.components(separatedBy: "\r\n")
        guard rows.first == "POST /translate HTTP/1.1" else { return .rejection(404, "未知接口") }
        var fields: [String: String] = [:]
        for row in rows.dropFirst() {
            let pair = row.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { return .rejection(400, "非法请求头") }
            let key = pair[0].lowercased()
            guard fields[key] == nil else { return .rejection(400, "重复请求头") }
            fields[key] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard fields["host"] == expectedHost, fields["transfer-encoding"] == nil,
              fields["authorization"] == "Bearer " + token else { return .rejection(403, "未授权") }
        guard fields["content-type"]?.lowercased().hasPrefix("application/json") == true else { return .rejection(400, "需要 JSON") }
        guard let lengthString = fields["content-length"], let length = Int(lengthString),
              length > 0, length <= 40_000 else { return .rejection(400, "非法长度") }
        let start = boundary.upperBound
        guard data.count - start >= length else { return .incomplete }
        guard data.count - start == length, let request = try? JSONDecoder().decode(WebRequest.self, from: data[start..<(start + length)]),
              !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, request.text.utf8.count <= 24_000
        else { return .rejection(400, "非法 JSON") }
        return .request(request)
    }
}
