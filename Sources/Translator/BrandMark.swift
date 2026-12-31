import AppKit

/// Two speech marks share a diagonal gap. Coordinates use a 208 × 232
/// drawing grid measured from the upper left of the symbol.
enum BrandMark {
    static func draw(in context: CGContext, rect: CGRect, color: CGColor) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: rect.width / 208, y: -rect.height / 232)
        context.setFillColor(color)
        context.move(to: CGPoint(x: 0, y: 0))
        context.addLine(to: CGPoint(x: 112, y: 0))
        context.addLine(to: CGPoint(x: 112, y: 76))
        context.addLine(to: CGPoint(x: 24, y: 156))
        context.addLine(to: CGPoint(x: 34, y: 94))
        context.addLine(to: CGPoint(x: 0, y: 94))
        context.closePath()
        context.move(to: CGPoint(x: 96, y: 138))
        context.addLine(to: CGPoint(x: 152, y: 86))
        context.addLine(to: CGPoint(x: 208, y: 86))
        context.addLine(to: CGPoint(x: 208, y: 184))
        context.addLine(to: CGPoint(x: 182, y: 184))
        context.addLine(to: CGPoint(x: 132, y: 232))
        context.addLine(to: CGPoint(x: 142, y: 184))
        context.addLine(to: CGPoint(x: 96, y: 184))
        context.closePath()
        context.fillPath()
    }

    @MainActor static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context, rect: bounds.insetBy(dx: 2, dy: 1), color: CGColor(gray: 0, alpha: 1))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Translator"
        return image
    }
}
