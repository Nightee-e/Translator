import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Generate the standard macOS representations directly from the same paths
/// as the menu item. The iconset is a build product, not a source asset.
@main struct MakeIcon {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                let file = directory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
                try render(pixels: points * scale, to: file)
            }
        }
    }

    private static func render(pixels: Int, to url: URL) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.coderInvalidValue)
        }
        let side = CGFloat(pixels)
        let margin = (side * 100 / 1024).rounded()
        let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: margin, dy: margin)
        let outline = RoundedRectangle(cornerRadius: tile.width * 0.225, style: .continuous)
        ctx.addPath(outline.path(in: tile).cgPath)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath()

        // Leave extra room for the diagonal and the two tails at Finder's
        // smallest sizes, where the gap would otherwise be under one pixel.
        let unit = tile.width / 384
        let mark = pixels <= 32 ? tile.insetBy(dx: tile.width * 0.18, dy: tile.height * 0.15)
                                : CGRect(x: margin + 88 * unit, y: margin + 70 * unit,
                                         width: 208 * unit, height: 232 * unit)
        BrandMark.draw(in: ctx, rect: mark, color: CGColor(gray: 1, alpha: 1))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
              else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
