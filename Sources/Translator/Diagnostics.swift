import SwiftUI
import ApplicationServices
import AVFoundation
import Speech
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

// All inputs are synthetic. This view does not use cloud transport, request
// permissions, download models, capture the screen/microphone or alter settings.
@MainActor final class LocalDiagnostics: ObservableObject {
    struct Check: Identifiable {
        let id: String
        var result = "未运行"
        var running = false
    }
    @Published private(set) var checks = [
        Check(id: "辅助功能权限"), Check(id: "屏幕录制权限"),
        Check(id: "麦克风权限"), Check(id: "Apple 英 → 中"),
        Check(id: "Apple 中 → 英"), Check(id: "Vision OCR（合成图片）"),
        Check(id: "英文语音模型"), Check(id: "中文语音模型")
    ]
    private var workers = [Int: Task<Void, Never>]()
    private var timers = [Int: Task<Void, Never>]()
    private var runID = UUID()
    var running: Bool { checks.contains { $0.running } }

    func run() {
        guard !running else { return }
        runID = UUID()
        checks[0].result = AXIsProcessTrusted() ? "已授权" : "未授权"
        checks[1].result = CGPreflightScreenCaptureAccess() ? "已授权" : "未授权或需重新启动应用"
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: checks[2].result = "已授权"
        case .notDetermined: checks[2].result = "未请求"
        case .denied: checks[2].result = "已拒绝"
        case .restricted: checks[2].result = "受限制"
        @unknown default: checks[2].result = "未知状态"
        }
        start(3) { try await Self.translation("Measure the voltage across the working electrode.", .enToZh) }
        start(4) { try await Self.translation("请测量工作电极两端的电压。", .zhToEn) }
        start(5) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("translator-diagnostic-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            try Self.createFixture(url)
            let output = try await TextCapture.recognizeImage(at: url)
            guard output.localizedCaseInsensitiveContains("Measure the voltage") else {
                return "未通过：识别结果「\(output)」"
            }
            return "通过： " + output
        }
        start(6) { await Self.speechStatus(.enToZh) }
        start(7) { await Self.speechStatus(.zhToEn) }
    }

    private func start(_ index: Int, operation: @escaping @MainActor () async throws -> String) {
        checks[index].result = "检测中…"
        checks[index].running = true
        let id = runID
        workers[index] = Task { @MainActor [weak self] in
            let result: String
            do { result = try await operation() }
            catch {
                let ns = error as NSError
                result = "未通过：\(error.localizedDescription) [\(ns.domain):\(ns.code)]"
            }
            guard !Task.isCancelled else { return }
            self?.finish(index, run: id, result: result)
        }
        timers[index] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.finish(index, run: id, result: "超时：30 秒未返回，尚未验证")
        }
    }

    private func finish(_ index: Int, run: UUID, result: String) {
        guard run == runID, checks[index].running else { return }
        timers.removeValue(forKey: index)?.cancel()
        workers.removeValue(forKey: index)?.cancel()
        checks[index].result = result
        checks[index].running = false
    }

    private static func translation(_ sample: String, _ direction: Direction) async throws -> String {
        let result = try await Engine.appleTranslate(sample, direction)
        let normalized = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != sample else {
            return "未通过：译文为空或与原文相同"
        }
        return "已返回译文（人工核对质量）： " + normalized
    }

    private static func speechStatus(_ direction: Direction) async -> String {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: direction.sourceLocale)) else {
            return "不可用：本机语音模块不支持该语种"
        }
        let module = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        let status = await AssetInventory.status(forModules: [module])
        return status == .installed ? "模型已安装（未采集声音）" : "模型未就绪：\(status)"
    }

    private static func createFixture(_ url: URL) throws {
        guard let ctx = CGContext(data: nil, width: 1000, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CoreError.message("无法生成测试图片")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 200))
        let text = NSAttributedString(string: "Measure the voltage", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 54, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        ctx.textPosition = CGPoint(x: 45, y: 75)
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CoreError.message("无法生成 PNG 测试图片")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CoreError.message("无法写入 PNG 测试图片") }
    }
}

struct LocalDiagnosticView: View {
    @StateObject private var diagnostic = LocalDiagnostics()
    var body: some View {
        GroupBox("本机诊断") {
            VStack(alignment: .leading, spacing: 10) {
                Text("使用合成测试数据，检查本地翻译、OCR、权限和语音模型。不上传、不录音、不下载。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(diagnostic.running ? "检测中…" : "运行本机诊断") { diagnostic.run() }
                        .disabled(diagnostic.running)
                    if diagnostic.running { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("复制结果") {
                        let summary = diagnostic.checks.map { "\($0.id)：\($0.result)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary, forType: .string)
                    }.disabled(diagnostic.running)
                }
                ForEach(diagnostic.checks) { check in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(check.id).font(.caption.weight(.semibold))
                        Text(check.result).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(6)
        }
    }
}
