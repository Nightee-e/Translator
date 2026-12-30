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
        Check(id: "英文语音模型"), Check(id: "中文语音模型"),
        Check(id: "内置专业术语")
    ]
    private var workers = [Int: Task<Void, Never>]()
    private var timers = [Int: Task<Void, Never>]()
    private var runID = UUID()
    var running: Bool { checks.contains { $0.running } }
    @Published private(set) var lastRun: Date?
    var summary: String {
        guard let lastRun else { return "" }
        let rows = checks.map { "\($0.id)：\($0.result)" }
        return (["本机诊断 \(lastRun.formatted(date: .numeric, time: .standard))"] + rows).joined(separator: "\n")
    }

    func run() {
        guard !running else { return }
        runID = UUID()
        lastRun = Date()
        checks[0].result = AXIsProcessTrusted() ? "已授权" : "未授权"
        checks[1].result = CGPreflightScreenCaptureAccess() ? "已授权" : "未授权或需重新启动应用"
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: checks[2].result = "已授权"
        case .notDetermined: checks[2].result = "未请求"
        case .denied: checks[2].result = "已拒绝"
        case .restricted: checks[2].result = "受限制"
        @unknown default: checks[2].result = "未知状态"
        }
        start(3) { try await Self.translation(.enToZh) }
        start(4) { try await Self.translation(.zhToEn) }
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
        start(8) { try await Self.professionalTerms() }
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

    static func translation(_ direction: Direction) async throws -> String {
        let sample = OfflineSample(direction)
        let result = try await Engine.appleTranslate(sample.source, direction)
        return "样句关键词通过： " + (try sample.validate(result))
    }

    static func professionalTerms() async throws -> String {
        let samples: [(Direction, String, String)] = [
            (.enToZh, "Check the counter electrode.", "对电极"),
            (.zhToEn, "催化剂加速了析氧反应。", "oxygen evolution reaction")
        ]
        for (direction, source, target) in samples {
            let plan = try Terminology(direction: direction, custom: []).plan(source)
            let result = try await Engine.translateLocal(source, direction, plan)
            guard result.provider.contains("· 专业"), result.text.localizedCaseInsensitiveContains(target)
            else { throw CoreError.message("未保留指定译法「\(target)」") }
        }
        return "通过 · \(Terminology.count) 组词条，中英双向样句已验证"
    }

    static func speechStatus(_ direction: Direction) async -> String {
        guard let recognizer = await LocalRecognizer.select(direction) else {
            return "不可用：本机语音模块不支持该语种"
        }
        let status = await AssetInventory.status(forModules: [recognizer.module])
        let label: String
        switch status {
        case .installed: label = "已安装"
        case .supported: label = "支持，尚未安装"
        case .downloading: label = "下载中"
        case .unsupported: label = "不支持"
        @unknown default: label = "状态未知"
        }
        return "\(direction.sourceLocale) · \(recognizer.name) · \(label)（\(status)，未采集声音）"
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
