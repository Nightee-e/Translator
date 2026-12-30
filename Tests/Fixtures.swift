import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

final class MemoryPreferences: TranslationPreferences {
    var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { values[key] as? String }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func object(forKey key: String) -> Any? { values[key] }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

enum OCRFixture {
    @discardableResult static func draw(_ line: String, at path: URL) throws -> CGImage {
        guard path.pathExtension == "png" else { throw CoreError.message("Specify PNG fixture path") }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 1850, height: 200, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CoreError.message("Unable to create synthetic OCR bitmap")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1850, height: 200))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 48, nil)
        let attributed = NSAttributedString(string: line, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        ctx.textPosition = CGPoint(x: 45, y: 75)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
        guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(path as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CoreError.message("Unable to serialize fixture")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CoreError.message("Unable to write fixture") }
        return image
    }
}
