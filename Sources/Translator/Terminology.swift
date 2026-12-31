import Foundation
import Translation

/// Original bilingual entries. Avoid forcing ambiguous everyday words such as
/// "cell", "current", "charge", "solution", or "potential" in isolation.
struct Terminology {
    static let builtIn = """
    working electrode=工作电极
    reference electrode=参比电极
    counter electrode=对电极
    auxiliary electrode=辅助电极
    positive electrode=正极
    negative electrode=负极
    electrode material=电极材料
    active material=活性材料
    rotating disk electrode=旋转圆盘电极
    glassy carbon electrode=玻碳电极
    standard hydrogen electrode=标准氢电极
    reversible hydrogen electrode=可逆氢电极
    saturated calomel electrode=饱和甘汞电极
    three-electrode system=三电极体系
    electrode potential=电极电位
    equilibrium potential=平衡电位
    half-wave potential=半波电位
    open-circuit potential=开路电位
    open-circuit voltage=开路电压
    overpotential=过电位
    voltage window=电压窗口
    potential window=电位窗口
    current density=电流密度
    exchange current density=交换电流密度
    limiting current density=极限电流密度
    leakage current=漏电流
    impedance=阻抗
    electrochemical impedance spectroscopy=电化学阻抗谱
    impedance spectrum=阻抗谱
    charge transfer resistance=电荷转移电阻
    interfacial resistance=界面电阻
    internal resistance=内阻
    equivalent circuit=等效电路
    interface=界面
    electric double layer=双电层
    double-layer capacitance=双电层电容
    cyclic voltammetry=循环伏安法
    linear sweep voltammetry=线性扫描伏安法
    chronoamperometry=计时安培法
    scan rate=扫描速率
    redox reaction=氧化还原反应
    oxygen evolution reaction=析氧反应
    oxygen reduction reaction=氧还原反应
    hydrogen evolution reaction=析氢反应
    electrocatalyst=电催化剂
    reaction kinetics=反应动力学
    activation energy=活化能
    diffusion coefficient=扩散系数
    mass transfer=传质
    electrolyte=电解液
    solid electrolyte=固态电解质
    solid electrolyte interphase=固体电解质界面膜
    separator=隔膜
    current collector=集流体
    lithium-ion battery=锂离子电池
    sodium-ion battery=钠离子电池
    lithium dendrite=锂枝晶
    specific capacity=比容量
    capacity retention=容量保持率
    coulombic efficiency=库仑效率
    faradaic efficiency=法拉第效率
    energy density=能量密度
    power density=功率密度
    cycle life=循环寿命
    state of charge=荷电状态
    depth of discharge=放电深度
    ionic conductivity=离子电导率
    electronic conductivity=电子电导率
    specific surface area=比表面积
    pore size distribution=孔径分布
    crystal structure=晶体结构
    lattice parameter=晶格参数
    grain boundary=晶界
    scanning electron microscopy=扫描电子显微术
    transmission electron microscopy=透射电子显微术
    X-ray diffraction=X射线衍射
    X-ray photoelectron spectroscopy=X射线光电子能谱
    Raman spectroscopy=拉曼光谱
    tensile strength=抗拉强度
    yield strength=屈服强度
    thermal conductivity=热导率
    cache=缓存
    cache hit=缓存命中
    cache miss=缓存未命中
    memory leak=内存泄漏
    race condition=竞态条件
    source code=源代码
    deadlock=死锁
    thread safety=线程安全
    garbage collection=垃圾回收
    unit test=单元测试
    integration test=集成测试
    regression test=回归测试
    version control=版本控制
    dependency injection=依赖注入
    event loop=事件循环
    data structure=数据结构
    speech recognition=语音识别
    acoustic echo cancellation=声学回声消除
    sample rate=采样率
    """
    static let count = builtIn.split(separator: "\n").count

    private let direction: Direction
    private let translations: [String: String]
    private let pattern: NSRegularExpression

    private static func normalized(_ s: String) -> String {
        s.lowercased().split { $0 == " " || $0 == "\t" || "-‐‑".contains($0) }.joined(separator: " ")
    }

    init(direction: Direction, custom: [Term]) throws {
        self.direction = direction
        var table: [String: String] = [:]
        let defaults = parseTerms(Self.builtIn, direction: direction)
        for term in defaults + custom {
            let key = Self.normalized(term.source)
            guard !key.isEmpty else { continue }
            table[key] = term.target
        }
        if direction == .enToZh {
            if table["liquid electrolyte"] == nil { table["liquid electrolyte"] = table["electrolyte"] }
            for term in defaults {
                let key = Self.normalized(term.source)
                if ["electrode","system","collector","dendrite","circuit","separator","reaction","ratio",
                    "condition","material","leak","test","loop","structure","coefficient","parameter","hit",
                    "overpotential","electrocatalyst"].contains(String(key.split(separator: " ").last ?? "")) {
                    if table[key + "s"] == nil { table[key + "s"] = table[key] }
                } else if key.hasSuffix("battery") || key.hasSuffix("density") || key.hasSuffix("boundary") {
                    let plural = String(key.dropLast()) + "ies"
                    if table[plural] == nil { table[plural] = table[key] }
                }
            }
        }
        translations = table
        // Leftmost, then longest. Escape every user-provided token and never
        // search replacement text, even if another entry matches that text.
        let keys = table.keys.sorted { $0.utf16.count > $1.utf16.count }
        let alternatives = keys.map { key in
            key.components(separatedBy: " ").map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: #"(?:[ \t]+|[-‐‑])"#)
        }.joined(separator: "|")
        let protected = #"`[^`\n]*`|(?:https?://|www\.)\S+|(?<![A-Za-z0-9_.+-])[A-Za-z0-9_.+-]+@[\w.-]+|(?<![A-Za-z0-9_-])[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+\b"#
        let terms = #"(?<![A-Za-z0-9_])("# + alternatives + #")(?![A-Za-z0-9_])"#
        pattern = try NSRegularExpression(pattern: protected + "|" + terms, options: [.caseInsensitive])
    }

    func plan(_ text: String) -> TermPlan {
        let source = text as NSString
        var hits: [TermPlan.Hit] = []
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard m.range(at: 1).location != NSNotFound else { continue }
            let token = source.substring(with: m.range)
            let key = Self.normalized(token)
            guard let target = translations[key],
                  permitted(key, in: source, at: m.range) else { continue }
            hits.append(.init(range: m.range, target: target))
        }
        return TermPlan(source: text, direction: direction, hits: hits)
    }

    private func permitted(_ key: String, in source: NSString, at range: NSRange) -> Bool {
        if range.length == source.length { return true }
        guard ["interface", "对电极", "separator", "separators", "隔膜", "electrolyte", "cache", "garbage collection", "deadlock"].contains(key) else { return true }
        // Restrict ambiguous terms to their own clause, not an unrelated paragraph.
        let stop = CharacterSet(charactersIn: "。！？!?；;\n.")
        let prior = min(120, range.location)
        let next = min(120, source.length - NSMaxRange(range))
        let before = source.substring(with: NSRange(location: range.location - prior, length: prior))
            .components(separatedBy: stop).last ?? ""
        let after = source.substring(with: NSRange(location: NSMaxRange(range), length: next))
            .components(separatedBy: stop).first ?? ""
        let context = (before + " " + after).lowercased()
        func has(_ words: [String]) -> Bool { words.contains { context.contains($0) } }
        switch key {
        case "interface":
            return has(["electrod", "electroly", "electrochem", "anode", "cathode", "double layer", "solid-liquid", "grain boundary"])
        case "对电极":
            // 对 + 电极 can be a preposition followed by an object.
            if after.range(of: #"^\s*(进行|施加|做|加以|实施|的影响|的作用|有影响|产生影响|造成|产生了|起到|表面进行|材料进行)"#, options: .regularExpression) != nil { return false }
            return before.range(of: #"(请|先|再|应|需要|可以|必须|针|相|面|一|这|那|两|分别|重新|然后|如何|我们|会|能)\s*$"#, options: .regularExpression) == nil
        case "separator", "separators", "隔膜":
            return has(["electrod","electroly","batter","lithium","cathode","anode","电池","电极","负极","正极","电解","锂离子"])
        case "electrolyte":
            return has(["cell","batter","electrod","lithium","anode","cathode","solvent","conductiv","ionic","molar","aqueous"])
        case "cache", "garbage collection", "deadlock":
            return has(["clear the cache", "clear ", "flush ", "app","comput","programm","memory","software","browser","thread","cache","data","disk","server","database","query","code","request","cpu","gpu","system","process","device","access","client","kernel","file","debug","compiler"])
        default: return true
        }
    }
}

struct TermPlan {
    struct Hit {
        let range: NSRange
        let target: String
    }
    let source: String
    let direction: Direction
    let hits: [Hit]

    var exact: String? {
        guard hits.count == 1, let hit = hits.first, hit.range.length == source.utf16.count else { return nil }
        return hit.target
    }

    @available(macOS 26.4, *)
    func attributed() -> AttributedString {
        let original = source as NSString
        var result = AttributedString()
        var offset = 0
        for hit in hits {
            result.append(AttributedString(original.substring(with: NSRange(location: offset, length: hit.range.location - offset))))
            var replacement = AttributedString(hit.target)
            replacement.translation.skipsTranslation = true
            result.append(replacement)
            offset = NSMaxRange(hit.range)
        }
        result.append(AttributedString(original.substring(from: offset)))
        return result
    }

    // Older Translation frameworks have no attributed input. Accept markers
    // only when each survives exactly once. An edited tag never reaches the UI.
    func marked() -> (text: String, restore: (String) -> String?) {
        var prefix = "ZQTERM"
        while source.localizedCaseInsensitiveContains(prefix) || hits.contains(where: { $0.target.localizedCaseInsensitiveContains(prefix) }) { prefix += "Z" }
        let masked = NSMutableString(string: source)
        let tags = hits.indices.map { "\(prefix)\($0)X" }
        for index in hits.indices.reversed() {
            masked.replaceCharacters(in: hits[index].range, with: tags[index])
        }
        return (masked as String, { response in
            var value = response
            for (i, tag) in tags.enumerated() {
                let parts = value.components(separatedBy: tag)
                guard parts.count == 2 else { return nil }
                value = parts.joined(separator: hits[i].target)
            }
            return value.localizedCaseInsensitiveContains(prefix) ? nil : value
        })
    }

    func verified(_ result: String) -> String? {
        let counts = Dictionary(grouping: hits, by: { $0.target.lowercased() })
        let lower = result.lowercased()
        for (target, occurrences) in counts {
            if direction == .zhToEn {
                let pattern = #"(?<![a-z0-9_])"# + NSRegularExpression.escapedPattern(for: target) + #"(?![a-z0-9_])"#
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      regex.numberOfMatches(in: lower, range: NSRange(location: 0, length: lower.utf16.count)) >= occurrences.count else { return nil }
            } else if lower.components(separatedBy: target).count - 1 < occurrences.count { return nil }
        }
        guard direction == .enToZh else { return result }
        // The system adds spaces around protected spans. Strip only Han/Han or
        // Han/punctuation padding, preserving line breaks and Latin unit spacing.
        return result.replacingOccurrences(of: #"(?<=[\p{Han}（「、，。；：！？])[ \t]+(?=[\p{Han}。，、；：！？）」])"#,
                                           with: "", options: .regularExpression)
    }
}

/// Only correct spoken Chinese terms for offline translation, including in mixed speech. Keep the displayed
/// transcript intact. Require the same first two characters and identical
/// pronunciation including tones across the complete technical term.
struct SpokenTerms {
    private struct Candidate {
        let text: String
        let pinyin: String
    }
    private let candidates: [String: [Candidate]]
    static let shared = SpokenTerms()
    init() {
        let entries = parseTerms(Terminology.builtIn, direction: .zhToEn).compactMap { entry -> Candidate? in
            let value = entry.source
            guard value.count >= 4, let sound = value.applyingTransform(.toLatin, reverse: false) else { return nil }
            return Candidate(text: value, pinyin: sound)
        }
        candidates = Dictionary(grouping: entries, by: { String($0.text.prefix(2)) })
    }

    func corrected(_ text: String) -> String {
        guard text.utf8.count <= 2048 else { return text }
        var remaining = text[...], result = ""
        while !remaining.isEmpty {
            let group = candidates[String(remaining.prefix(2))] ?? []
            let matches = group.filter { entry in
                let prefix = String(remaining.prefix(entry.text.count))
                if prefix == entry.text { return true }
                guard prefix.count == entry.text.count,
                      zip(prefix, entry.text).filter({ $0 != $1 }).count <= 2 else { return false }
                return prefix.applyingTransform(.toLatin, reverse: false) == entry.pinyin
            }
            if matches.count == 1, let match = matches.first {
                result += match.text
                remaining = remaining.dropFirst(match.text.count)
            } else {
                result.append(remaining.removeFirst())
            }
        }
        return result
    }
}
