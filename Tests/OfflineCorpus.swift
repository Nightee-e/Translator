// Synthetic test pairs. The opposite text is a reference, never a model input
// or a dictionary entry. Test both directions from the original sources.
struct BilingualPair {
    let en: String
    let zh: String
    init(_ en: String, _ zh: String) { self.en = en; self.zh = zh }
    func source(_ d: Direction) -> String { d == .enToZh ? en : zh }
    func target(_ d: Direction) -> String { d == .enToZh ? zh : en }
}

enum OfflineCorpus {
    typealias Pair = BilingualPair
    static let controls = [
        Pair("apple", "苹果"), Pair("battery", "电池"), Pair("voltage", "电压"),
        Pair("water", "水"), Pair("temperature", "温度"), Pair("computer", "计算机")
    ]

    static let domain: [(term: Pair, context: Pair)] = [
        (Pair("working electrode", "工作电极"),
         Pair("Polish the working electrode before each test.", "每次测试前都要抛光工作电极。")),
        (Pair("reference electrode", "参比电极"),
         Pair("Check the reference electrode for bubbles.", "检查参比电极中是否有气泡。")),
        (Pair("counter electrode", "对电极"),
         Pair("We used a platinum wire as the counter electrode.", "我们用铂丝作对电极。")),
        (Pair("impedance", "阻抗"),
         Pair("The impedance decreased as the temperature rose.", "温度升高时，阻抗降低。")),
        (Pair("electrolyte", "电解液"),
         Pair("Replace the electrolyte in the cell.", "更换电池中的电解液。")),
        (Pair("overpotential", "过电位"),
         Pair("The catalyst reduced the overpotential by 35 mV.", "催化剂使过电位降低了35毫伏。")),
        (Pair("current density", "电流密度"),
         Pair("Keep the current density constant.", "保持电流密度恒定。")),
        (Pair("open-circuit potential", "开路电位"),
         Pair("Record the open-circuit potential after 15 minutes.", "15分钟后记录开路电位。")),
        (Pair("cyclic voltammetry", "循环伏安法"),
         Pair("We studied the reaction using cyclic voltammetry.", "我们用循环伏安法研究了该反应。")),
        (Pair("charge transfer resistance", "电荷转移电阻"),
         Pair("The coating increased the charge transfer resistance.", "涂层增大了电荷转移电阻。")),
        (Pair("electrochemical impedance spectroscopy", "电化学阻抗谱"),
         Pair("We used electrochemical impedance spectroscopy to study the interface.", "我们用电化学阻抗谱研究界面。")),
        (Pair("electric double layer", "双电层"),
         Pair("An electric double layer forms at the interface.", "界面处形成双电层。")),
        (Pair("separator", "隔膜"),
         Pair("The separator prevents contact between the two electrodes.", "隔膜防止两个电极接触。")),
        (Pair("coulombic efficiency", "库仑效率"),
         Pair("The coulombic efficiency reached 99.8% after ten cycles.", "十次循环后，库仑效率达到99.8%。")),
        (Pair("oxygen evolution reaction", "析氧反应"),
         Pair("The catalyst accelerates the oxygen evolution reaction.", "催化剂加速了析氧反应。")),
        (Pair("scan rate", "扫描速率"),
         Pair("Double the scan rate and repeat the test.", "将扫描速率加倍并重复测试。")),
        (Pair("cache", "缓存"),
         Pair("Clear the cache after updating the app.", "更新应用后清空缓存。")),
        (Pair("memory leak", "内存泄漏"),
         Pair("The profiler detected a memory leak.", "性能分析工具检测到内存泄漏。")),
        (Pair("race condition", "竞态条件"),
         Pair("A race condition caused the app to freeze.", "竞态条件导致应用卡死。")),
        (Pair("source code", "源代码"),
         Pair("Compile the source code again.", "请重新编译源代码。"))
    ]

    static let general: [(String, Pair)] = [
        ("日常", Pair("Could you tell me where to pick up my luggage?", "请问在哪里取行李？")),
        ("日常", Pair("If the train is late, please wait for me by the north exit.", "如果火车晚点，请在北出口等我。")),
        ("时间", Pair("The meeting was moved from Tuesday to Thursday at 9:15.", "会议从周二改到了周四9:15。")),
        ("否定", Pair("Do not close the window until the export finishes.", "导出完成之前不要关闭窗口。")),
        ("比较", Pair("The second sample is no more than half as heavy as the first.", "第二个样品的重量不超过第一个的一半。")),
        ("歧义", Pair("The cell was charged while the current was recorded.", "给电池充电的同时记录电流。")),
        ("歧义", Pair("The cell divided twice under the microscope.", "显微镜下的细胞分裂了两次。")),
        ("数值", Pair("The temperature fell from 25.0 °C to −5.2 °C.", "温度从25.0 °C降至−5.2 °C。")),
        ("单位", Pair("Maintain 2.50 ± 0.05 V for 30 s at 10 mA/cm².", "在10 mA/cm²下保持2.50 ± 0.05 V，持续30 s。")),
        ("混排", Pair("At pH 7.4, sample B-12 contains 0.10 mol/L NaCl.", "在pH 7.4时，样品B-12含有0.10 mol/L NaCl。")),
        ("标识符", Pair("Keep sample_id unchanged and save the file as run_07.csv.", "保持sample_id不变，将文件保存为run_07.csv。")),
        ("换行", Pair("1. Open the file.\n2. Check the units.\n3. Save a copy.", "1. 打开文件。\n2. 检查单位。\n3. 保存副本。"))
    ]
}
