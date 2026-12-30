import AppKit

/// A short text, centred, in the rounded system font.
final class Label {
    private let fill: CTLine, stroke: CTLine, origin: CGPoint

    init(_ text: String, size: CGFloat) {
        var font = NSFont.systemFont(ofSize: size, weight: .heavy)
        if let d = font.fontDescriptor.withDesign(.rounded) { font = NSFont(descriptor: d, size: size) ?? font }
        func line(_ colour: CGColor) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [.font: font, .foregroundColor: NSColor(cgColor: colour)!]))
        }
        fill = line(Effects.ink)
        stroke = line(Effects.paper)
        origin = CGPoint(x: -CTLineGetBoundsWithOptions(fill, .useOpticalBounds).midX, y: -size * 0.36)
    }

    func draw(_ c: CGContext, outline: CGFloat) {
        if outline > 0 {
            c.setTextDrawingMode(.stroke); c.setStrokeColor(Effects.paper); c.setLineWidth(outline * 2); c.setLineJoin(.round)
            c.textPosition = origin; CTLineDraw(stroke, c)
        }
        c.setTextDrawingMode(.fill); c.textPosition = origin; CTLineDraw(fill, c)
    }

    // The sleeping cat repeats the same sizes at a steady refresh rate. Keep exact
    // type sizes (no bitmap scaling) and bound storage even on variable refresh displays.
    private static let zeds: NSCache<NSNumber, Label> = {
        let c = NSCache<NSNumber, Label>()
        c.countLimit = 96
        return c
    }()
    static func zed(size: CGFloat) -> Label {
        let key = NSNumber(value: Double(size))
        if let label = zeds.object(forKey: key) { return label }
        let label = Label("z", size: size)
        zeds.setObject(label, forKey: key)
        return label
    }
}
