import Foundation

@main struct CoreTests {
    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ description: String) {
            if !condition() { fatalError("FAIL: \(description)") }
            print("PASS: \(description)"); count += 1
        }
        let english = OfflineSample(.enToZh), chinese = OfflineSample(.zhToEn)
        check((try? english.validate("  测量工作电极的电压。\n")) == "测量工作电极的电压。", "English sample checks Chinese terms")
        check((try? chinese.validate("Check the VOLTAGE across the Working\nElectrode.")) != nil, "Chinese sample allows English case and line breaks")
        check((try? english.validate(" \n")) == nil, "blank diagnostic translation fails")
        check((try? chinese.validate(chinese.source)) == nil, "echoed input fails")
        check((try? english.validate(english.source + " 工作电极 电压")) == nil, "source echoed with terms fails")
        check((try? chinese.validate("Record the voltage.")) == nil, "missing diagnostic term fails")
        check((try? english.validate("The voltage is low.")) == nil, "wrong target language fails")
        let rates = Rates(input: 0.7, output: 1.95)
        check(abs(rates.cost(input: 300_000, output: 300_000) - 0.795) < 0.000001, "historical cost estimate")
        var l = Ledger(day: Ledger.dayKey())
        check(l.reserve(0.6, limit: 1), "reserve before dispatch")
        check(!l.reserve(0.5, limit: 1), "parallel overspend blocked")
        l.settle(0.6, input: 100_000, output: 100_000, rates: rates)
        check(abs(l.usage.total - 0.265) < 0.000001, "actual token reconciliation")
        check(l.reserve(0.7, limit: 1), "refund unused reservation")
        check(l.usage.requests == 2 && l.usage.uncertain == 0.7, "network uncertainty kept")
        let encoded = try JSONEncoder().encode(l)
        let decoded = try JSONDecoder().decode(Ledger.self, from: encoded)
        check(decoded.usage == l.usage, "ledger round trip")
        l.roll(Date().addingTimeInterval(86400 * 2))
        check(l.usage == Usage(), "calendar day reset")
        var c = BoundedCache<String, Int>(capacity: 2)
        c.set("one", 1); c.set("two", 2)
        check(c.get("one") == 1, "cache hit")
        c.set("three", 3)
        check(c.get("two") == nil && c.get("one") == 1, "LRU eviction")
        check(parseTerms("impedance=阻抗\ninvalid", direction: .enToZh) == [Term(source:"impedance",target:"阻抗")], "terminology parsing")
        check(parseTerms("impedance=阻抗", direction: .zhToEn) == [Term(source:"阻抗",target:"impedance")], "reverse terminology")
        let body = try QwenRequest.body(text:"Measure impedance.", direction:.enToZh, terms:[Term(source:"impedance",target:"阻抗"),Term(source:"copper",target:"铜")], maxTokens: 128)
        let obj = try JSONSerialization.jsonObject(with: body) as! [String:Any]
        let options = obj["translation_options"] as! [String:Any]
        check((obj["messages"] as? [[String:String]])?.count == 1, "Qwen single user message")
        check((options["terms"] as? [[String:String]])?.count == 1, "only matching terminology sent")
        check(options["target_lang"] as? String == "Chinese", "language direction")
        check((try? QwenRequest.endpoint("https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")) != nil, "official endpoint")
        check((try? QwenRequest.endpoint("https://dashscope.aliyuncs.com.evil.example/compatible-mode/v1/chat/completions")) == nil, "credential exfiltration hostname blocked")
        check((try? QwenRequest.endpoint("http://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")) == nil, "insecure endpoint blocked")
        var gate = FinalSegmentGate()
        check(!gate.accept(text:"draft",final:false,end:1), "no draft translation")
        check(gate.accept(text:"final",final:true,end:2), "final segment allowed")
        check(!gate.accept(text:"duplicate",final:true,end:2), "duplicate final dropped")
        check(gate.accept(text:"next",final:true,end:3), "later segment accepted")
        let fixture = Data(#"{"choices":[{"message":{"content":"阻抗"}}],"usage":{"prompt_tokens":8,"completion_tokens":4}}"#.utf8)
        let response = try JSONDecoder().decode(QwenRequest.Response.self, from: fixture)
        check(response.choices.first?.message.content == "阻抗" && response.usage?.completion_tokens == 4, "provider response fixture")
        let json = Data(#"{"text":"hello world","direction":"英 → 中"}"#.utf8)
        func packet(_ token: String, host: String = "127.0.0.1:18765", extra: String = "") -> Data {
            var data = Data("POST /translate HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(token)\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\n\(extra)\r\n".utf8)
            data.append(json); return data
        }
        if case .request(let request) = BridgeRequestParser.parse(packet("secret"), token:"secret") {
            check(request.text == "hello world" && request.direction == .enToZh, "authenticated browser request")
        } else { fatalError("valid browser request rejected") }
        func rejected(_ packet: Data, expected: Int) -> Bool {
            if case .rejection(let code, _) = BridgeRequestParser.parse(packet, token:"secret") { return code == expected }
            return false
        }
        check(rejected(packet("wrong"), expected:403), "browser wrong token denied")
        check(rejected(packet("secret", host:"evil.example"), expected:403), "browser foreign host denied")
        check(rejected(packet("secret", extra:"Content-Length: 0\r\n"), expected:400), "duplicate length denied")
        check(rejected(packet("secret", extra:"Transfer-Encoding: chunked\r\n"), expected:403), "chunked injection denied")
        if case .incomplete = BridgeRequestParser.parse(packet("secret").dropLast(), token:"secret") {
            check(true, "fragmented body waits")
        } else { fatalError("partial request should wait") }
        check(rejected(packet("secret") + Data([0]), expected:400), "trailing bytes denied")
        print("\(count) checks passed")
    }
}
