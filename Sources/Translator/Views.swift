import AppKit
import SwiftUI
import Translation

struct RootView: View {
    @ObservedObject var model: Model
    let lookup: LookupController
    @StateObject private var preparation = OfflinePreparation()

    var body: some View {
        Group {
            switch model.tab {
            case .text: TranslationView(model: model, engine: model.engine)
            case .audio: AudioView(audio: model.audio, model: model)
            case .browser: BrowserView(bridge: model.browser)
            case .settings:
                SettingsView(engine: model.engine, diagnostics: model.diagnostics, preparation: preparation, lookup: lookup)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .translationTask(preparation.configuration) { session in await preparation.prepare(session) }
    }
}

extension View {
    func readingSurface(radius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.06), lineWidth: 1))
    }
}

struct SymbolButton: View {
    let label: String
    let symbol: String
    let action: () -> Void
    init(_ label: String, _ symbol: String, action: @escaping () -> Void) {
        self.label = label
        self.symbol = symbol
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .help(label)
    }
}

@MainActor private final class CopyFeedback: ObservableObject {
    @Published var copied = false
    private var reset: Task<Void, Never>?

    func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(text, forType: .string)
        reset?.cancel()
        reset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.copied = false }
        }
    }
}

struct CopyButton: View {
    let text: String
    let label: String
    var iconOnly = false
    @StateObject private var feedback = CopyFeedback()

    var body: some View {
        let title = feedback.copied ? "已复制" : label
        let symbol = feedback.copied ? "checkmark" : "doc.on.doc"
        Group {
            if iconOnly {
                SymbolButton(title, symbol) { feedback.copy(text) }
            } else {
                Button(title, systemImage: symbol) { feedback.copy(text) }
            }
        }
        .disabled(text.isEmpty)
        .onChange(of: text) { feedback.copied = false }
    }
}

struct TranslationView: View {
    @ObservedObject var model: Model
    @ObservedObject var engine: Engine
    var quick = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var source: String { model.direction == .enToZh ? "英语" : "简体中文" }
    private var target: String { model.direction == .enToZh ? "简体中文" : "英语" }
    private var empty: Bool { model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GeometryReader { proxy in
            let stacked = proxy.size.width < 680
            let inset: CGFloat = quick ? 10 : 16
            VStack(spacing: quick ? 8 : 12) {
                panes(stacked: stacked)
                    .readingSurface(radius: quick ? 15 : 22)
                if !model.status.isEmpty && !model.busy {
                    Text(model.status)
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(3).textSelection(.enabled).help(model.status)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                }
                controls(compact: proxy.size.width < 580)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, inset)
            .padding(.top, quick ? 4 : 8)
            .padding(.bottom, inset)
        }
        .onAppear { focused = true }
        .onChange(of: model.dictating) { if !model.dictating { focused = true } }
    }

    private func panes(stacked: Bool) -> some View {
        let axis = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let inset: CGFloat = quick ? 14 : (stacked ? 18 : 30)
        let pointSize: CGFloat = quick ? 17 : (stacked ? 20 : 23)
        let font = Font.system(size: pointSize)
        return axis {
            VStack(alignment: .leading, spacing: quick ? 5 : 14) {
                HStack(spacing: 4) {
                    Text(source).font(.system(size: quick ? 14 : 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.dictating {
                        if model.dictationState == .preparing || model.dictationState == .finishing {
                            ProgressView().controlSize(.small)
                        }
                        Text(model.dictationState == .listening ? "正在聆听" :
                             (model.dictationState == .preparing ? "准备中" : "定稿中"))
                            .font(.caption).foregroundStyle(.secondary)
                        SymbolButton("停止语音输入", "stop.circle.fill") { model.finishDictation() }
                            .foregroundStyle(.red).disabled(model.dictationState == .finishing)
                    } else {
                        SymbolButton("语音输入，" + source, "mic") { model.startDictation() }
                            .foregroundStyle(Color.accentColor).disabled(model.busy)
                    }
                    if !model.input.isEmpty && !model.dictating {
                        SymbolButton("清空", "xmark.circle.fill") { model.input = ""; focused = true }
                            .foregroundStyle(.secondary)
                    }
                }.frame(height: 30)
                ZStack(alignment: .topLeading) {
                    if model.dictating {
                        ScrollView {
                            Text(model.displayedInput.isEmpty ? "请说" + source : model.displayedInput)
                                .foregroundStyle(model.displayedInput.isEmpty ? .secondary : .primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .defaultScrollAnchor(.bottom, for: .sizeChanges)
                    } else {
                        TextEditor(text: $model.input)
                            .focused($focused)
                            .scrollContentBackground(.hidden)
                            .accessibilityLabel("原文，" + source)
                            .padding(.horizontal, -5)
                        if model.input.isEmpty {
                            Text("输入文本").foregroundStyle(.tertiary).allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .font(font).lineSpacing(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, inset).padding(.vertical, inset - 4)
            .padding(.bottom, stacked ? 8 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if stacked { Divider().padding(.horizontal, inset) }
            else { Divider().padding(.top, 72).padding(.bottom, inset) }

            VStack(alignment: .leading, spacing: quick ? 5 : 14) {
                HStack(spacing: 4) {
                    Text(target).font(.system(size: quick ? 14 : 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    if !model.output.isEmpty && !model.updating && !model.dictating {
                        SymbolButton("朗读译文", "speaker.wave.2") {
                            model.speak(model.output, language: model.direction.targetLocale)
                        }
                        CopyButton(text: model.output, label: "复制译文", iconOnly: true)
                    }
                }.frame(height: 30)
                ScrollView {
                    Group {
                        if model.busy {
                            Text("翻译中…").foregroundStyle(.secondary)
                        } else if model.output.isEmpty {
                            Text("译文").foregroundStyle(.tertiary)
                        } else {
                            Text(model.output).textSelection(.enabled)
                                .foregroundStyle(model.updating ? .secondary : .primary)
                        }
                    }
                    .font(font).lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(model.dictating ? .bottom : .top, for: .initialOffset)
                .id(model.output)
            }
            .padding(.horizontal, inset).padding(.vertical, inset - 4)
            .padding(.top, stacked ? 8 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: stacked ? .center : .top) {
            Button {
                model.swapLanguages()
                focused = true
            } label: {
                Image(systemName: stacked ? "arrow.up.arrow.down" : "arrow.left.arrow.right")
                    .font(.system(size: quick ? 14 : 16, weight: .medium))
                    .rotationEffect(.degrees(model.direction == .enToZh ? 0 : 180))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.direction)
                    .frame(width: quick ? 20 : 26, height: quick ? 20 : 26)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .controlSize(quick ? .regular : .large)
            .disabled(model.dictating)
            .accessibilityLabel("交换语言，当前从" + source + "翻译到" + target)
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .help("交换语言  ⇧⌘S")
            .padding(.top, stacked ? 0 : 21)
        }
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 14) {
            Group {
                Button("粘贴", systemImage: "doc.on.clipboard") { model.paste(); focused = true }
                    .help("粘贴剪贴板文本")
                Button("截图", systemImage: "viewfinder") { model.capture(true, inPlace: true) }
                    .help("截图识别  ⇧⌘O")
            }
            .disabled(model.dictating)
            .labelStyle(TranslationActionLabel(compact: compact))
            .buttonStyle(.borderless)
            if quick {
                SymbolButton("在主窗口打开", "arrow.up.left.and.arrow.down.right") { model.openInput() }
            } else {
                SymbolButton("快速翻译  ⇧⌘T", "pip.enter") { model.showQuick?() }
            }
            Spacer(minLength: 4)
            if model.busy {
                ProgressView().controlSize(.small)
                Button("取消") { model.cancel() }.keyboardShortcut(.cancelAction)
            } else {
                let provider = model.provider.isEmpty
                    ? (engine.cloudEnabled ? (engine.hasKey ? "Qwen 云翻译" : "未设置密钥") : "Apple 离线")
                    : model.provider
                let current = model.updating ? "离线翻译中…" : provider
                Text(current).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail).help(current)
                Button { model.translate() } label: {
                    HStack(spacing: 6) {
                        Text(engine.cloudEnabled && engine.hasKey ? "云翻译" : "翻译").fontWeight(.medium)
                        Image(systemName: "arrow.right").font(.caption.weight(.bold))
                    }.padding(.horizontal, quick ? 2 : 8)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .controlSize(quick ? .regular : .large)
                .keyboardShortcut(.return, modifiers: .command)
                .help("翻译  ⌘↩").disabled(empty || model.dictating)
            }
        }
        .frame(minHeight: quick ? 30 : 36)
    }
}

private struct TranslationActionLabel: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 15, weight: .medium))
            if !compact { configuration.title }
        }
        .frame(minWidth: 30, minHeight: 30)
        .contentShape(Rectangle())
    }
}
