import SwiftUI
import Translation

// Keep the download attached to the window even when the user switches tabs.
@MainActor final class OfflinePreparation: ObservableObject {
    @Published private(set) var configuration: TranslationSession.Configuration?
    @Published private(set) var feedback = ""

    func request() {
        guard configuration == nil else { return }
        feedback = "正在准备语言包…"
        let pair = Direction.enToZh
        configuration = .init(source: pair.appleSource, target: pair.appleTarget)
    }

    func prepare(_ session: TranslationSession) async {
        defer { configuration = nil }
        do {
            try await session.prepareTranslation()
            for direction in Direction.allCases { try await Engine.requireAppleAssets(direction) }
            feedback = "中英双向语言包已就绪。可运行本机诊断检查实际译文。"
        } catch is CancellationError {
            feedback = "已取消准备语言包。"
        } catch { feedback = error.localizedDescription }
    }
}

struct SettingsView: View {
    @ObservedObject var engine: Engine
    let diagnostics: LocalDiagnostics
    @ObservedObject var preparation: OfflinePreparation
    @ObservedObject var lookup: LookupController

    var body: some View {
        Form {
            Section("离线翻译") {
                HStack {
                    Label("英语与简体中文", systemImage: "character.bubble")
                    Spacer()
                    if preparation.configuration != nil { ProgressView().controlSize(.small) }
                    Button("下载语言包") { preparation.request() }
                        .disabled(preparation.configuration != nil)
                        .help("下载中英离线语言包")
                }
                if !preparation.feedback.isEmpty {
                    Text(preparation.feedback).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle(isOn: $lookup.enabled) {
                    Label("在其他应用中长按查词", systemImage: "hand.tap")
                    Text("用力点按或按住约 0.4 秒查词。按住已有选区可直接翻译。")
                }.toggleStyle(.switch)
                if lookup.enabled {
                    if #available(macOS 27.3, *) {
                        HStack {
                            Text(lookup.trusted ? "仅在获准的应用中取词" : "需要为目标应用授权")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("显示应用位置") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                            Button("前往系统设置") { TextCapture.requestAccessibility() }
                        }
                        Text("在「系统与 App 保护覆盖」中添加 Translator，选择允许查词的应用。")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Text(lookup.monitoring ? "已开启 · 仅本机处理" :
                                 (lookup.trusted ? "监听未启动" : "需要辅助功能权限"))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !lookup.trusted { Button("请求授权") { TextCapture.requestAccessibility() } }
                            if !lookup.monitoring { Button("重新检查") { lookup.refresh() } }
                        }
                    }
                }
                Toggle("普通按住至 1.1 秒时翻译整句", isOn: $lookup.autoSentence)
                    .toggleStyle(.switch)
            } header: { Text("长按查词") }
            footer: { Text("在原文框中可直接试用。建议将系统的「查询与数据检测器」设为三指轻点，避免两个弹窗同时出现。部分应用只支持按住。") }
            Section("专业术语") {
                Toggle(isOn: $engine.professional) {
                    Text("离线专业翻译")
                    Text("内置 \(Terminology.count) 组电化学、材料与软件术语。自定义译法优先。")
                }
                .toggleStyle(.switch)
                DisclosureGroup("自定义术语") {
                    Text("每行一组 英文=中文，双向匹配。开启云翻译后，匹配的自定义术语会随原文发送。")
                        .font(.callout).foregroundStyle(.secondary)
                    TextEditor(text: $engine.terms)
                        .font(.system(.body, design: .monospaced))
                        .accessibilityLabel("专业术语")
                        .frame(height: 112)
                }
            }
            DiagnosticSection(diagnostic: diagnostics)
            Section("云翻译") {
                Toggle(isOn: $engine.cloudEnabled) {
                    Text("Qwen-MT-Flash")
                    Text("开启后向百炼发送原文和匹配术语。语音只发送定稿文本。")
                }
                .toggleStyle(.switch)
                DisclosureGroup("服务地址与密钥") {
                    TextField("百炼 HTTPS 地址", text: $engine.endpoint)
                    HStack {
                        SecureField(engine.hasKey ? "已保存在钥匙串，输入可替换" : "API Key", text: $engine.keyDraft)
                        Button("保存") { saveKey(engine.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)) }
                            .disabled(engine.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("删除", role: .destructive) { saveKey("") }.disabled(!engine.hasKey)
                    }
                    if !engine.settingsFeedback.isEmpty { Text(engine.settingsFeedback).foregroundStyle(.secondary) }
                }
                DisclosureGroup {
                    TextField("每日预算（元）", value: $engine.dailyLimit, format: .number)
                    TextField("每百万输入 Token（元）", value: $engine.inputRate, format: .number)
                    TextField("每百万输出 Token（元）", value: $engine.outputRate, format: .number)
                    Text("今日 \(engine.usage.requests) 次请求，输入 \(engine.usage.input)，输出 \(engine.usage.output) Token。")
                    Text("估算含未确认费用。超出预算会尝试离线翻译，实际费用以服务商账单为准。")
                        .font(.callout).foregroundStyle(.secondary)
                } label: {
                    LabeledContent("费用与预算", value: String(format: "今日约 ¥%.4f / ¥%.2f", engine.usage.total, engine.dailyLimit))
                        .monospacedDigit()
                }
            }
            Section("快捷键") {
                LabeledContent("快速翻译", value: "⇧⌘T")
                LabeledContent("划词翻译", value: "⇧⌘D")
                LabeledContent("截图翻译", value: "⇧⌘O")
                LabeledContent("交换语言", value: "⇧⌘S")
                LabeledContent("翻译", value: "⌘↩")
            }
            Section {
                HStack {
                    Label("划词翻译", systemImage: "accessibility")
                    Spacer()
                    Button("请求辅助功能权限") { TextCapture.requestAccessibility() }
                }
            } header: { Text("系统权限") }
            footer: { Text("截图、系统音频与麦克风权限会在使用相关功能时请求。") }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 740)
        .onAppear { engine.refreshDay() }
    }

    private func saveKey(_ value: String) {
        do {
            try engine.saveKey(value)
            engine.keyDraft = ""
            engine.settingsFeedback = value.isEmpty ? "密钥已删除" : "已保存至钥匙串"
        } catch { engine.settingsFeedback = error.localizedDescription }
    }
}

private struct DiagnosticSection: View {
    @ObservedObject var diagnostic: LocalDiagnostics

    var body: some View {
        Section {
            HStack {
                Label("本机诊断", systemImage: "stethoscope")
                if diagnostic.running {
                    ProgressView().controlSize(.small)
                } else if let date = diagnostic.lastRun {
                    Text(date, style: .time).foregroundStyle(.secondary)
                }
                Spacer()
                if diagnostic.lastRun != nil {
                    CopyButton(text: diagnostic.summary, label: "复制结果", iconOnly: true)
                        .disabled(diagnostic.running)
                }
                Button(diagnostic.running ? "检测中…" : "运行诊断") { diagnostic.run() }
                    .disabled(diagnostic.running)
            }
            if diagnostic.lastRun != nil {
                ForEach(diagnostic.checks) { check in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(check.id).frame(width: 140, alignment: .leading)
                        Text(check.result).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } footer: {
            Text("用合成样例检查翻译和文字识别，并查看权限与语音模型状态。不会录音、下载或上传数据。")
        }
    }
}
