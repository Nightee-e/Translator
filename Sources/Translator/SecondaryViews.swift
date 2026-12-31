import SwiftUI

struct AudioView: View {
    @ObservedObject var audio: AudioController
    @ObservedObject var model: Model
    private var active: Bool { audio.running || audio.preparing || audio.stopping }
    private var hasCaptions: Bool {
        !audio.lines.isEmpty || !audio.systemDraft.isEmpty || !audio.micDraft.isEmpty
    }
    private var description: String {
        if audio.mode == .dual { return "两路分别识别，同时显示原文和译文" }
        let language = audio.mode == .system ? audio.systemLanguage : audio.micLanguage
        switch language {
        case .automatic: return "自动识别中文和英语"
        case .english: return "听英语，显示英文原文和中文译文"
        case .chinese: return "听中文，显示中文原文和英文译文"
        }
    }

    private func languagePicker(_ input: CaptionSource, selection: Binding<CaptionLanguage>) -> some View {
        HStack(spacing: 6) {
            Label(input.rawValue, systemImage: input.symbol).foregroundStyle(.secondary)
            Picker(input.rawValue + "识别语言", selection: selection) {
                ForEach(CaptionLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize()
            .accessibilityLabel(input.rawValue + "识别语言")
        }
        .disabled(active)
        .help(active ? "停止采集后可更改语言" : "中英混说时选自动识别，按整句的主要语言翻译。固定方向只用一个语音模型。")
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Picker("字幕来源", selection: $audio.mode) {
                    Text("系统音频").tag(AudioMode.system)
                    Text("麦克风").tag(AudioMode.microphone)
                    Text("同时采集").tag(AudioMode.dual)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(active)
                Spacer()
                Menu {
                    if audio.mode != .microphone {
                        Picker("音频来源", selection: $audio.selectedApp) {
                            Text("所有应用").tag("")
                            ForEach(audio.availableApps) { app in Text(app.name).tag(app.id) }
                        }
                        Button(audio.refreshingApps ? "读取中…" : "刷新应用列表") { audio.refreshApps() }
                            .disabled(audio.refreshingApps)
                        Divider()
                    }
                    if audio.mode != .system {
                        Toggle("麦克风语音处理（实验）", isOn: $audio.voiceProcessing)
                    }
                    if audio.mode == .system {
                        Toggle("朗读译文，播报时暂停识别（实验）", isOn: $audio.speakSystemTranslations)
                    }
                } label: { Label("音频选项", systemImage: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).fixedSize().disabled(active)
                Button("悬浮字幕", systemImage: "macwindow") { model.showOverlay?() }
                    .buttonStyle(.borderless)
            }.padding(.horizontal, 6)
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    if audio.mode != .microphone { languagePicker(.system, selection: $audio.systemLanguage) }
                    if audio.mode == .dual { Divider().frame(height: 16) }
                    if audio.mode != .system { languagePicker(.microphone, selection: $audio.micLanguage) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                Divider().padding(.horizontal, 16)
                Group {
                    if hasCaptions { transcript }
                    else {
                        VStack(spacing: 10) {
                            Image(systemName: "waveform").font(.system(size: 36, weight: .medium))
                                .foregroundStyle(Color.accentColor).padding(.bottom, 4)
                            Text(audio.running ? "正在聆听…" : description)
                                .font(.title3.weight(.semibold))
                            if audio.mode != .microphone, let app = audio.availableApps.first(where: { $0.id == audio.selectedApp }) {
                                Text(app.name).foregroundStyle(.secondary)
                            }
                            Text("仅在开始后采集，不保存录音，不回传译音。")
                                .foregroundStyle(.secondary)
                        }.multilineTextAlignment(.center).padding(16)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .readingSurface()
            HStack {
                Circle().fill(audio.running ? Color.green : (audio.preparing ? Color.orange : Color.secondary))
                    .frame(width: 7, height: 7)
                Text(audio.status).foregroundStyle(.secondary).lineLimit(2).help(audio.status)
                Spacer()
                if audio.running || audio.preparing {
                    Button("停止", systemImage: "stop.fill") { audio.stop() }.tint(.red)
                } else {
                    Button("开始采集", systemImage: "play.fill") {
                        model.haltSpeech()
                        audio.start()
                    }.disabled(audio.stopping || model.dictating)
                }
            }
            .controlSize(.large).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .padding(.horizontal, 4)
        }
        .padding(16).padding(.top, 2)
    }

    private var transcript: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(audio.lines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                let system = line.input == .system
                                Label(line.input.rawValue, systemImage: line.input.symbol)
                                    .foregroundStyle(system ? Color.accentColor : Color.orange)
                                Text(line.direction.rawValue).foregroundStyle(.secondary)
                                Spacer()
                                Text(line.provider).foregroundStyle(.secondary)
                            }.font(.caption)
                            Text(line.source).foregroundStyle(.secondary).textSelection(.enabled)
                            Text(line.translated.isEmpty ? "翻译中…" : line.translated)
                                .font(.system(size: 18, weight: .medium)).textSelection(.enabled)
                        }
                        Divider()
                    }
                    ForEach(CaptionSource.allCases, id: \.self) { input in
                        CaptionDraft(audio: audio, input: input)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(20)
            }
            .onAppear { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: audio.lines.last?.id) { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: audio.lines.last?.translated) { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: audio.systemDraft) { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: audio.micDraft) { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: audio.systemPreview) { scroll.scrollTo("end", anchor: .bottom) }
            .onChange(of: audio.micPreview) { scroll.scrollTo("end", anchor: .bottom) }
        }
    }
}

private struct CaptionDraft: View {
    @ObservedObject var audio: AudioController
    let input: CaptionSource

    var body: some View {
        let system = input == .system
        let source = system ? audio.systemDraft : audio.micDraft
        let preview = system ? audio.systemPreview : audio.micPreview
        let direction = system ? audio.systemDirection : audio.micDirection
        if !source.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text([input.rawValue, direction?.rawValue, "离线预览"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Text(source).foregroundStyle(.secondary)
                if !preview.isEmpty {
                    Text(preview).font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

struct OverlayView: View {
    @ObservedObject var audio: AudioController
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if audio.lines.isEmpty && audio.systemDraft.isEmpty && audio.micDraft.isEmpty {
                    Label(audio.status, systemImage: "waveform").foregroundStyle(.secondary)
                }
                ForEach(CaptionSource.allCases, id: \.self) { input in
                    let hasDraft = input == .system ? !audio.systemDraft.isEmpty : !audio.micDraft.isEmpty
                    if hasDraft {
                        CaptionDraft(audio: audio, input: input)
                    } else if let latest = audio.lines.last(where: { $0.input == input }) {
                        Label(input.rawValue + " · " + latest.direction.rawValue, systemImage: input.symbol)
                            .font(.caption).foregroundStyle(.secondary)
                        Text(latest.source).font(.system(size: 15)).foregroundStyle(.secondary)
                        Text(latest.translated.isEmpty ? "翻译中…" : latest.translated)
                            .font(.system(size: 21, weight: .semibold)).textSelection(.enabled)
                    }
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .defaultScrollAnchor(.center, for: .alignment)
        .background(.regularMaterial)
    }
}

struct BrowserView: View {
    @ObservedObject var bridge: BrowserBridge
    private var started: Bool { !bridge.token.isEmpty }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "globe").font(.system(size: 26)).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Chrome 双语阅读").font(.headline)
                        Text(bridge.status).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if started {
                        Button(bridge.enabled ? "断开连接" : "取消") { bridge.stop() }
                    } else {
                        Button("启动连接") { bridge.start() }.buttonStyle(.borderedProminent)
                    }
                }.padding(.vertical, 5)
                if bridge.enabled {
                    LabeledContent("会话令牌") {
                        CopyButton(text: bridge.token, label: "复制令牌")
                    }
                }
            } footer: {
                Text("每次启动连接会生成新令牌。点击扩展中的翻译按钮后，才会处理当前页的前 60 个合适段落。")
            }
            Section("连接浏览器") {
                step(1, "在 Chrome 打开 chrome://extensions，启用开发者模式。")
                step(2, "选择“加载已解压的扩展程序”，打开项目里的 BrowserExtension 文件夹。")
                step(3, "启动本机连接，复制令牌并粘贴到扩展中，点击“翻译当前页面”。")
            }
        }
        .formStyle(.grouped).frame(maxWidth: 680)
    }

    private func step(_ number: Int, _ instruction: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "\(number).circle").foregroundStyle(Color.accentColor)
                .accessibilityLabel("第 \(number) 步")
            Text(instruction).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 3)
    }
}
