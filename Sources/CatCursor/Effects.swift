import AppKit
import simd

/// What the hot spot looks like.
enum DotStyle { case dot, beam, yarn, hidden }

/// Everything drawn around the cat. Coordinates: cat units, origin = hot spot, y up.
struct Effects {
    enum Kind { case spark, heart, zed, dust, bubble }
    struct Bit { var kind: Kind, born: Double, life: Float, at: SIMD2<Float>, drift: SIMD2<Float>, size: Float, seed: Float }
    var bits: [Bit] = []

    static let ink = CGColor(srgbRed: 0.10, green: 0.10, blue: 0.115, alpha: 1)
    static let paper = CGColor(srgbRed: 0.985, green: 0.982, blue: 0.975, alpha: 1)
    static let teal = CGColor(srgbRed: 0.36, green: 0.68, blue: 0.62, alpha: 1)
    static let coral = CGColor(srgbRed: 0.90, green: 0.42, blue: 0.38, alpha: 1)
    static let amber = CGColor(srgbRed: 0.95, green: 0.72, blue: 0.25, alpha: 1)

    mutating func add(_ k: Kind, _ now: Double, life: Float, at: SIMD2<Float>, drift: SIMD2<Float> = .zero, size: Float = 1) {
        bits.append(Bit(kind: k, born: now, life: life, at: at, drift: drift, size: size, seed: Float.random(in: 0...1)))
    }
    mutating func prune(_ now: Double) { bits.removeAll { now - $0.born > Double($0.life) } }

    // MARK: drawing

    static func spinner(_ c: CGContext, _ turn: Float) {
        for i in 0..<8 {
            let k = Float(i) / 8, th = -(turn + k * 2 * .pi)
            let p = CGPoint(x: CGFloat(cos(th)) * 8.6, y: CGFloat(sin(th)) * 8.6)
            let r = 0.7 + 1.0 * CGFloat(1 - k)
            c.setFillColor(paper); c.fillEllipse(in: CGRect(x: p.x - r - 0.8, y: p.y - r - 0.8, width: 2 * r + 1.6, height: 2 * r + 1.6))
            c.setFillColor(ink.copy(alpha: CGFloat(1 - k * 0.75))!); c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
    }

    // Independent of the angle. Rasterise once at the renderer’s native scale.
    static func yarnBase(_ c: CGContext) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: CGColor(gray: 0, alpha: 0.25))
        c.setFillColor(paper)
        c.fillEllipse(in: CGRect(x: -9.6, y: -9.6, width: 19.2, height: 19.2))
        c.restoreGState()
        c.setFillColor(coral)
        c.fillEllipse(in: CGRect(x: -8, y: -8, width: 16, height: 16))
    }

    private static let threadInk = CGColor(srgbRed: 0.66, green: 0.23, blue: 0.21, alpha: 1)
    private static let bundles: [(CGFloat, CGRect, CGPath)] = {
        let specs: [(CGFloat, CGFloat)] = [(0.35, -8), (2.3, 0.5), (4.3, 1.5)]
        return specs.map { angle, first in
            let path = CGMutablePath()
            for y in stride(from: first, to: 8, by: 2.6) {
                path.move(to: CGPoint(x: -8, y: y - 1.5))
                path.addQuadCurve(to: CGPoint(x: 8, y: y - 1.5), control: CGPoint(x: 0, y: y + 2.4))
            }
            return (angle, CGRect(x: -8, y: first, width: 16, height: 16), path)
        }
    }()

    static func wind(_ c: CGContext, _ roll: Float) {
        c.saveGState()
        c.setFillColor(coral)
        c.addEllipse(in: CGRect(x: -8, y: -8, width: 16, height: 16))
        c.clip()
        c.rotate(by: CGFloat(roll))
        c.setStrokeColor(threadInk)
        c.setLineWidth(0.95)
        c.setLineCap(.round)
        for (angle, rect, path) in bundles {
            c.saveGState()
            c.rotate(by: angle)
            c.clip(to: rect)
            c.fill(rect)
            c.addPath(path)
            c.strokePath()
            c.restoreGState()
        }
        c.restoreGState()
        c.setFillColor(paper); c.fillEllipse(in: CGRect(x: -2.2, y: -2.2, width: 4.4, height: 4.4))
        c.setFillColor(ink); c.fillEllipse(in: CGRect(x: -1.3, y: -1.3, width: 2.6, height: 2.6))
    }

    static func yarn(_ c: CGContext, _ roll: Float) {
        yarnBase(c)
        wind(c, roll)
    }

    static func heart(_ c: CGContext, _ p: CGPoint, _ s: CGFloat, _ alpha: CGFloat) {
        let h = CGMutablePath()
        h.move(to: CGPoint(x: p.x, y: p.y - s))
        h.addCurve(to: CGPoint(x: p.x, y: p.y + 0.45 * s), control1: CGPoint(x: p.x - 1.9 * s, y: p.y + 0.3 * s), control2: CGPoint(x: p.x - 0.8 * s, y: p.y + 1.5 * s))
        h.addCurve(to: CGPoint(x: p.x, y: p.y - s), control1: CGPoint(x: p.x + 0.8 * s, y: p.y + 1.5 * s), control2: CGPoint(x: p.x + 1.9 * s, y: p.y + 0.3 * s))
        c.setAlpha(alpha); c.setLineJoin(.round)
        c.addPath(h); c.setStrokeColor(paper); c.setLineWidth(2.4); c.strokePath()
        c.addPath(h); c.setFillColor(coral); c.fillPath(); c.setAlpha(1)
    }

    static func star(_ c: CGContext, _ p: CGPoint, _ s: CGFloat) {
        let h = CGMutablePath()
        for i in 0..<10 {
            let a = CGFloat(i) * .pi / 5 + .pi / 2, r = i % 2 == 0 ? s : s * 0.45
            let q = CGPoint(x: p.x + cos(a) * r, y: p.y + sin(a) * r)
            if i == 0 { h.move(to: q) } else { h.addLine(to: q) }
        }
        h.closeSubpath(); c.setLineJoin(.round)
        c.addPath(h); c.setStrokeColor(paper); c.setLineWidth(2.2); c.strokePath()
        c.addPath(h); c.setFillColor(amber); c.fillPath()
    }

    // The sleeping cat repeats the same sizes at a steady refresh rate. Keep exact
    // type sizes (no bitmap scaling) and bound storage even on variable refresh displays.
    private final class Label {
        let fill: CTLine, stroke: CTLine, origin: CGPoint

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
    }

    private static let zeds: NSCache<NSNumber, Label> = {
        let c = NSCache<NSNumber, Label>()
        c.countLimit = 96
        return c
    }()
    private static let meow = Label("喵~", size: 11.5)

    private static func zed(size: CGFloat) -> Label {
        let key = NSNumber(value: Double(size))
        if let label = zeds.object(forKey: key) { return label }
        let label = Label("z", size: size)
        zeds.setObject(label, forKey: key)
        return label
    }

    private static func label(_ c: CGContext, _ layout: Label, _ p: CGPoint, angle: CGFloat = 0,
                              outline: CGFloat = 0, alpha: CGFloat = 1) {
        c.saveGState(); c.setAlpha(alpha); c.translateBy(x: p.x, y: p.y); c.rotate(by: angle)
        if outline > 0 {
            c.setTextDrawingMode(.stroke); c.setStrokeColor(paper); c.setLineWidth(outline * 2); c.setLineJoin(.round)
            c.textPosition = layout.origin; CTLineDraw(layout.stroke, c)
        }
        c.setTextDrawingMode(.fill); c.textPosition = layout.origin; CTLineDraw(layout.fill, c)
        c.restoreGState()
    }

    func zedCentre(_ now: Double) -> SIMD2<Float> {
        var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
        for b in bits where b.kind == .zed {
            let p = b.at + b.drift * (Float(now - b.born) / b.life)
            lo = simd_min(lo, p); hi = simd_max(hi, p)
        }
        return (lo + hi) * 0.5
    }

    func dust(_ now: Double) -> [SIMD4<Float>] {
        bits.compactMap { b in
            guard b.kind == .dust else { return nil }
            let k = Float(now - b.born) / b.life, p = b.at + b.drift * k
            return SIMD4(p.x, p.y, b.size * (0.6 + k), 0.35 * (1 - k))
        }
    }

    func drawOver(_ c: CGContext, _ now: Double) {
        for b in bits {
            let k = Float(now - b.born) / b.life, p = b.at + b.drift * k
            let at = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            switch b.kind {
            case .spark:
                // short strokes bursting out from under the paw
                let e = 1 - (1 - k) * (1 - k), inner = 7.5 + 5.5 * e, outer = inner + 5.0 * (1 - k) + 0.4
                let path = CGMutablePath()
                for i in 0..<7 {
                    let a = Float.pi * (1.06 + 0.88 * Float(i) / 6)
                    let d = SIMD2(cos(a), sin(a) * 0.72)
                    path.move(to: CGPoint(x: CGFloat(d.x * inner) + at.x, y: CGFloat(d.y * inner) + at.y))
                    path.addLine(to: CGPoint(x: CGFloat(d.x * outer) + at.x, y: CGFloat(d.y * outer) + at.y))
                }
                c.setAlpha(CGFloat(1 - k * k)); c.setLineCap(.round)
                c.addPath(path); c.setStrokeColor(Effects.paper); c.setLineWidth(3.6); c.strokePath()
                c.addPath(path); c.setStrokeColor(Effects.ink); c.setLineWidth(1.7); c.strokePath(); c.setAlpha(1)
            case .heart:
                let wob = CGFloat(sin(k * 7 + b.seed * 6)) * 1.6
                Effects.heart(c, CGPoint(x: at.x + wob, y: at.y), CGFloat(b.size) * CGFloat(min(1, k * 6)), CGFloat(min(1, (1 - k) * 3)))
            case .zed:
                let s = CGFloat(b.size) * CGFloat(0.55 + 0.6 * k)
                Effects.label(c, Effects.zed(size: s), CGPoint(x: at.x + CGFloat(sin(k * 5)) * 1.5, y: at.y), angle: -0.15, outline: 1.1, alpha: CGFloat(min(1, k * 5) * min(1, (1 - k) * 3)))
            case .bubble:
                let pop = CGFloat(min(1, k * 9)), over = 1 + 0.18 * sin(min(1, k * 5) * .pi)
                c.saveGState(); c.translateBy(x: at.x, y: at.y); c.scaleBy(x: pop * CGFloat(over), y: pop * CGFloat(over))
                c.setAlpha(CGFloat(min(1, (1 - k) * 6)))
                let side: CGFloat = b.size
                    .sign == .minus ? -1 : 1
                let body = CGMutablePath()
                body.addRoundedRect(in: CGRect(x: -14, y: -8, width: 28, height: 16), cornerWidth: 8, cornerHeight: 8)
                let tip = CGMutablePath()
                tip.move(to: CGPoint(x: -side * 7, y: -6)); tip.addLine(to: CGPoint(x: -side * 11, y: -13)); tip.addLine(to: CGPoint(x: -side * 1, y: -7)); tip.closeSubpath()
                c.setLineJoin(.round); c.setStrokeColor(Effects.ink); c.setLineWidth(2.6)
                c.addPath(tip); c.strokePath(); c.addPath(body); c.strokePath()
                c.setFillColor(Effects.paper); c.addPath(tip); c.fillPath(); c.addPath(body); c.fillPath()
                Effects.label(c, Effects.meow, CGPoint(x: 0.6, y: 0))
                c.restoreGState()
            case .dust: break
            }
        }
    }
}
