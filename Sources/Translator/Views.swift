import SwiftUI
import Translation
import AppKit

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

struct RootView: View {
    @ObservedObject var model: Model
    @StateObject private var preparation = OfflinePreparation()
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "character.bubble.fill").font(.system(size: 23)).foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Translator").font(.system(size: 17, weight: .semibold))
                        Text("中英翻译工作台").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.bottom, 21)
                ForEach(Tab.allCases) { tab in
                    Button {
                        model.tab = tab
                    } label: {
                        Label(tab.rawValue, systemImage: tab.icon)
                            .font(.system(size: 13, weight: model.tab == tab ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(model.tab == tab ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Spacer()
                BudgetBadge(engine: model.engine)
            }
            .padding(18).frame(width: 206)
            .background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                switch model.tab {
                case .text: TextView(model: model)
                case .audio: AudioView(audio: model.audio, model: model)
                case .browser: BrowserView(bridge: model.browser, model: model)
                case .settings: SettingsView(engine: model.engine, diagnostics: model.diagnostics, preparation: preparation)
                }
            }.padding(26).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.frame(minWidth: 760, minHeight: 510)
        .translationTask(preparation.configuration) { session in await preparation.prepare(session) }
    }
}

struct BudgetBadge: View {
    @ObservedObject var engine: Engine
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(engine.cloudEnabled ? "今日云端费用（估算）" : "离线翻译模式").font(.caption).foregroundStyle(.secondary)
            Text(String(format: "¥%.4f / ¥%.2f", engine.usage.total, engine.dailyLimit)).font(.system(size: 15, weight: .medium, design: .monospaced))
            ProgressView(value: min(1, engine.usage.total / max(0.001, engine.dailyLimit)))
            Text("含未确认扣费预留").font(.caption2).foregroundStyle(.secondary)
        }.onAppear { engine.refreshDay() }
    }
}

struct TextView: View {
    @ObservedObject var model: Model
    @FocusState var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("文本翻译").font(.largeTitle.bold())
            HStack {
                Picker("翻译方向", selection: $model.direction) {
                    ForEach(Direction.allCases, id: \.self) { d in Text(d.rawValue).tag(d) }
                }.pickerStyle(.segmented).frame(width: 210)
                Spacer()
                Button("粘贴", systemImage: "clipboard") { model.paste() }
                Button("截图 OCR", systemImage: "viewfinder") { model.capture(true) }
            }
            GroupBox {
                TextEditor(text: $model.input)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .focused($focused).frame(minHeight: 125, maxHeight: .infinity)
            } label: { Text("原文").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            HStack {
                Text(model.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if model.busy { ProgressView().controlSize(.small); Button("取消") { model.cancel() } }
                else {
                    Button("翻译", systemImage: "arrow.right") { model.translate() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [.command])
                        .disabled(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            GroupBox {
                ScrollView {
                    Text(model.output.isEmpty ? "译文将在此显示" : model.output)
                        .foregroundStyle(model.output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled).font(.system(size: 15))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }.frame(minHeight: 130, maxHeight: .infinity)
            } label: {
                HStack {
                    Text("译文").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.speak(model.output, language: model.direction.targetLocale) } label: { Image(systemName: "speaker.wave.2") }.help("朗读译文").disabled(model.output.isEmpty)
                    Button { model.copy(model.output) } label: { Image(systemName: "doc.on.doc") }.help("复制译文").disabled(model.output.isEmpty)
                }.buttonStyle(.borderless)
            }
            Text("全局快捷键：⌘⇧T 输入 · ⌘⇧D 划词 · ⌘⇧O 截图")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { focused = true }
    }
}

struct AudioView: View {
    @ObservedObject var audio: AudioController
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("实时字幕").font(.largeTitle.bold())
            HStack {
                Picker("采集通道", selection: $audio.mode) {
                    ForEach(AudioMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(maxWidth: 300).disabled(audio.running || audio.preparing || audio.stopping)
                Spacer()
                Button("悬浮字幕", systemImage: "macwindow") { model.showOverlay?() }
            }
            if audio.mode != .microphone {
                HStack {
                    Picker("系统音频来源", selection: $audio.selectedApp) {
                        Text("所有应用").tag("")
                        ForEach(audio.availableApps) { app in Text(app.name).tag(app.id) }
                    }
                    Button(audio.refreshingApps ? "读取中…" : "刷新应用") { audio.refreshApps() }
                        .disabled(audio.refreshingApps)
                }.disabled(audio.running || audio.preparing || audio.stopping)
            }
            Toggle("麦克风 Apple Voice Processing（实验）", isOn: $audio.voiceProcessing)
                .disabled(audio.running || audio.preparing || audio.stopping || audio.mode == .system)
            if audio.mode == .system {
                Toggle("实验性译音播报（播报期间暂停识别）", isOn: $audio.speakSystemTranslations).disabled(audio.running || audio.preparing || audio.stopping)
            }
            Text("双向模式：系统音频英文 → 中文，麦克风中文 → 英文。默认不保存录音，不自动回传译音；建议使用耳机。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Circle().fill(audio.running ? Color.green : (audio.preparing ? Color.orange : Color.secondary)).frame(width: 8, height: 8)
                Text(audio.status).font(.caption)
                Spacer()
                if audio.running || audio.preparing { Button("停止") { audio.stop() }.buttonStyle(.borderedProminent).tint(.red) }
                else { Button("开始采集") { model.haltSpeech(); audio.start() }.buttonStyle(.borderedProminent).disabled(audio.stopping) }
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(audio.lines) { line in
                            CaptionRow(line: line)
                        }
                        if !audio.systemDraft.isEmpty { draft("系统", audio.systemDraft) }
                        if !audio.micDraft.isEmpty { draft("麦克风", audio.micDraft) }
                        if audio.lines.isEmpty && audio.systemDraft.isEmpty && audio.micDraft.isEmpty {
                            Text("开始采集后显示原文及译文。").foregroundStyle(.secondary).padding(.vertical, 30)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(12)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                .onChange(of: audio.lines.last?.id) { _, _ in scroll.scrollTo("end", anchor: .bottom) }
                .onChange(of: audio.systemDraft) { _, _ in scroll.scrollTo("end", anchor: .bottom) }
                .onChange(of: audio.micDraft) { _, _ in scroll.scrollTo("end", anchor: .bottom) }
            }
        }
    }
    func draft(_ name: String, _ text: String) -> some View {
        Text("\(name) · 识别中  \(text)").foregroundStyle(.secondary).font(.callout)
    }
}
struct CaptionRow: View {
    let line: Caption
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(line.direction == .enToZh ? "系统音频" : "麦克风")
                .font(.caption2.weight(.semibold)).foregroundStyle(line.direction == .enToZh ? Color.blue : Color.orange)
            Text(line.source).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Text(line.translated.isEmpty ? "翻译中…" : line.translated).font(.system(size: 16, weight: .medium)).textSelection(.enabled)
            if !line.provider.isEmpty { Text(line.provider).font(.caption2).foregroundStyle(.secondary) }
            Divider()
        }
    }
}
struct OverlayView: View {
    @ObservedObject var audio: AudioController
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let latest = audio.lines.last {
                Text(latest.source).font(.system(size: 15)).foregroundStyle(.secondary)
                Text(latest.translated.isEmpty ? "翻译中…" : latest.translated).font(.system(size: 20, weight: .semibold)).textSelection(.enabled)
            } else { Text(audio.status).font(.headline) }
            if !audio.systemDraft.isEmpty { Text(audio.systemDraft).font(.callout).foregroundStyle(.secondary) }
            if !audio.micDraft.isEmpty { Text(audio.micDraft).font(.callout).foregroundStyle(.secondary) }
        }.padding(16).frame(minWidth: 450, maxWidth: .infinity, minHeight: 115, alignment: .leading)
    }
}
struct BrowserView: View {
    @ObservedObject var bridge: BrowserBridge
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("网页翻译").font(.largeTitle.bold())
            Text("Chrome 扩展使用同一个翻译引擎，不保存 API Key。只在点击翻译时处理当前页面；跳过含公式、代码及表格的段落。").foregroundStyle(.secondary)
            GroupBox("本机连接") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Circle().fill(bridge.enabled ? Color.green : Color.secondary).frame(width: 8, height: 8)
                        Text(bridge.status); Spacer()
                        Button(bridge.enabled ? "断开连接" : "启动连接") { if bridge.enabled { bridge.stop() } else { bridge.start() } }.buttonStyle(.borderedProminent)
                    }
                    if bridge.enabled {
                        HStack {
                            Text("会话令牌").foregroundStyle(.secondary); Spacer()
                            Button("复制令牌", systemImage: "doc.on.doc") { model.copy(bridge.token) }
                        }
                        Text("每次启动生成新令牌，扩展关闭浏览器会话后需重新填写。").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(6)
            }
            Text("安装 Chrome 扩展").font(.headline)
            Text("1. 打开 chrome://extensions，开启开发者模式。\n2. 点击「加载已解压的扩展程序」，选择项目的 BrowserExtension 目录。\n3. 打开扩展，粘贴连接令牌并点击翻译。")
                .textSelection(.enabled).lineSpacing(6)
            Spacer()
            Text("当前仅 Chrome；Safari 适配及 Interline 代码迁移尚未完成。").font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct SettingsView: View {
    @ObservedObject var engine: Engine
    let diagnostics: LocalDiagnostics
    @ObservedObject var preparation: OfflinePreparation
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("设置").font(.largeTitle.bold())
                GroupBox("翻译服务") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("使用 Qwen-MT-Flash 云翻译", isOn: $engine.cloudEnabled)
                        Text("开启后，原文与匹配术语将发送给百炼。语音录音不上传；只发送本地识别定稿。").font(.caption).foregroundStyle(.secondary)
                        TextField("百炼 Chat Completions HTTPS 地址", text: $engine.endpoint)
                        HStack {
                            SecureField(engine.hasKey ? "已保存 Key（输入以替换）" : "API Key", text: $engine.keyDraft)
                            Button("保存") { do { try engine.saveKey(engine.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)); engine.keyDraft = ""; engine.settingsFeedback = "已保存至 Keychain" } catch { engine.settingsFeedback = error.localizedDescription } }.disabled(engine.keyDraft.isEmpty)
                            Button("删除") { do { try engine.saveKey(""); engine.keyDraft = ""; engine.settingsFeedback = "密钥已删除" } catch { engine.settingsFeedback = error.localizedDescription } }.disabled(!engine.hasKey)
                        }
                        Text(engine.settingsFeedback).font(.caption).foregroundStyle(.secondary)
                        Divider()
                        HStack {
                            Button("下载中英离线语言包") { preparation.request() }
                                .disabled(preparation.configuration != nil)
                            if preparation.configuration != nil { ProgressView().controlSize(.small) }
                        }
                        Text(preparation.feedback).font(.caption).foregroundStyle(.secondary)
                    }.padding(6)
                }
                GroupBox("费用控制") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { Text("每日预算（人民币）"); Spacer(); TextField("¥", value: $engine.dailyLimit, format: .number).frame(width: 100) }
                        HStack { Text("每百万输入 Token / 元"); Spacer(); TextField("输入", value: $engine.inputRate, format: .number).frame(width: 100) }
                        HStack { Text("每百万输出 Token / 元"); Spacer(); TextField("输出", value: $engine.outputRate, format: .number).frame(width: 100) }
                        Text("当前费率为可编辑估算值，请按实际区域和账单核对。超出预算自动尝试本地翻译，非服务商硬限额。").font(.caption).foregroundStyle(.secondary)
                        Text("今日 \(engine.usage.input) 输入 / \(engine.usage.output) 输出 Token · \(engine.usage.requests) 请求").font(.caption)
                    }.padding(6)
                }
                GroupBox("专业术语（英文=中文，每行一项）") {
                    TextEditor(text: $engine.terms).font(.system(.body, design: .monospaced)).frame(minHeight: 100)
                }
                LocalDiagnosticView(diagnostic: diagnostics)
                GroupBox("系统权限") {
                    VStack(alignment: .leading, spacing: 8) {
                        Button("请求辅助功能权限") { TextCapture.requestAccessibility() }
                        Text("截图、系统音频与麦克风均按需请求相应系统权限。").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
        }
    }
}

struct QuickView: View {
    @ObservedObject var model: Model
    @FocusState private var focus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("方向", selection: $model.direction) {
                    ForEach(Direction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 175)
                Spacer()
                Button("粘贴") { model.paste() }
                Button { model.show?() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("打开主窗口")
            }
            TextEditor(text: $model.input).font(.system(size: 14)).scrollContentBackground(.hidden)
                .padding(6).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8)).frame(minHeight: 80).focused($focus)
            HStack {
                Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if model.busy { Button("取消") { model.cancel() } }
                else { Button("翻译") { model.translate() }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(model.input.isEmpty) }
            }
            ScrollView {
                Text(model.output.isEmpty ? "译文将在此显示" : model.output).font(.system(size: 15)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8)).frame(minHeight: 100)
            HStack {
                Spacer()
                Button("朗读", systemImage: "speaker.wave.2") { model.speak(model.output, language: model.direction.targetLocale) }.disabled(model.output.isEmpty)
                Button("复制译文", systemImage: "doc.on.doc") { model.copy(model.output) }.disabled(model.output.isEmpty)
            }
        }.padding(16).frame(minWidth: 400, minHeight: 300).onAppear { focus = true }
    }
}
