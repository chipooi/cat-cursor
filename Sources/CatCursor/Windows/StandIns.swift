// What the shared code uses of Apple's frameworks, in the few forms it uses them.
import WinHost

// MARK: simd

@inline(__always) func simd_dot(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { (a * b).sum() }
@inline(__always) func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
@inline(__always) func simd_dot(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float { (a * b).sum() }
@inline(__always) func simd_length(_ a: SIMD2<Float>) -> Float { simd_dot(a, a).squareRoot() }
@inline(__always) func simd_length(_ a: SIMD3<Float>) -> Float { simd_dot(a, a).squareRoot() }
@inline(__always) func simd_distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length(a - b) }
@inline(__always) func simd_normalize(_ a: SIMD2<Float>) -> SIMD2<Float> { a / simd_length(a) }
@inline(__always) func simd_normalize(_ a: SIMD3<Float>) -> SIMD3<Float> { a / simd_length(a) }
@inline(__always) func simd_min(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> { a.replacing(with: b, where: b .< a) }
@inline(__always) func simd_min(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a.replacing(with: b, where: b .< a) }
@inline(__always) func simd_max(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> { a.replacing(with: b, where: b .> a) }
@inline(__always) func simd_max(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a.replacing(with: b, where: b .> a) }
@inline(__always) func simd_clamp(_ v: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> { simd_min(simd_max(v, a), b) }

struct simd_float3x3 {
    var columns: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    init(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) { columns = (a, b, c) }
    init(diagonal d: SIMD3<Float>) { self.init(SIMD3(d.x, 0, 0), SIMD3(0, d.y, 0), SIMD3(0, 0, d.z)) }

    static func * (m: Self, v: SIMD3<Float>) -> SIMD3<Float> { m.columns.0 * v.x + m.columns.1 * v.y + m.columns.2 * v.z }
    static func * (a: Self, b: Self) -> Self { Self(a * b.columns.0, a * b.columns.1, a * b.columns.2) }
    var inverse: Self {
        func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        let (a, b, c) = columns, x = cross(b, c), y = cross(c, a), z = cross(a, b), d = 1 / simd_dot(a, x)
        return Self(SIMD3(x.x, y.x, z.x) * d, SIMD3(x.y, y.y, z.y) * d, SIMD3(x.z, y.z, z.z) * d)
    }
}

// MARK: drawing

typealias CGFloat = Double
struct CGPoint { var x = 0.0, y = 0.0 }
struct CGSize { var width = 0.0, height = 0.0 }
struct CGRect {
    var x, y, width, height: Double
    init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
}

struct CGColor {
    var c: HostColour
    init(srgbRed r: Double, green g: Double, blue b: Double, alpha a: Double) { c = HostColour(r: Float(r), g: Float(g), b: Float(b), a: Float(a)) }
    init(gray: Double, alpha: Double) { self.init(srgbRed: gray, green: gray, blue: gray, alpha: alpha) }
    func copy(alpha: Double) -> CGColor? { var k = self; k.c.a = Float(alpha); return k }
}

typealias CGPath = CGMutablePath
/// A path in the form `host_fill` takes it.
final class CGMutablePath {
    private(set) var run: [Float] = []

    private func add(_ kind: Float, _ points: CGPoint...) {
        run.append(kind)
        for p in points { run.append(Float(p.x)); run.append(Float(p.y)) }
    }
    func move(to p: CGPoint) { add(0, p) }
    func addLine(to p: CGPoint) { add(1, p) }
    func addQuadCurve(to p: CGPoint, control: CGPoint) { add(2, control, p) }
    func addCurve(to p: CGPoint, control1: CGPoint, control2: CGPoint) { add(3, control1, control2, p) }
    func closeSubpath() { run.append(4) }
    func addPath(_ p: CGMutablePath) { run += p.run }

    func addRoundedRect(in r: CGRect, cornerWidth w: Double, cornerHeight h: Double) {
        let k = 0.44771525, a = r.x, b = r.x + r.width, c = r.y, d = r.y + r.height      // 1 - the circle constant
        move(to: CGPoint(x: a + w, y: c)); addLine(to: CGPoint(x: b - w, y: c))
        addCurve(to: CGPoint(x: b, y: c + h), control1: CGPoint(x: b - w * k, y: c), control2: CGPoint(x: b, y: c + h * k))
        addLine(to: CGPoint(x: b, y: d - h))
        addCurve(to: CGPoint(x: b - w, y: d), control1: CGPoint(x: b, y: d - h * k), control2: CGPoint(x: b - w * k, y: d))
        addLine(to: CGPoint(x: a + w, y: d))
        addCurve(to: CGPoint(x: a, y: d - h), control1: CGPoint(x: a + w * k, y: d), control2: CGPoint(x: a, y: d - h * k))
        addLine(to: CGPoint(x: a, y: c + h))
        addCurve(to: CGPoint(x: a + w, y: c), control1: CGPoint(x: a, y: c + h * k), control2: CGPoint(x: a + w * k, y: c))
        closeSubpath()
    }
    func addEllipse(in r: CGRect) { addRoundedRect(in: r, cornerWidth: r.width / 2, cornerHeight: r.height / 2) }
    func addRect(_ r: CGRect) {
        move(to: CGPoint(x: r.x, y: r.y)); addLine(to: CGPoint(x: r.x + r.width, y: r.y))
        addLine(to: CGPoint(x: r.x + r.width, y: r.y + r.height)); addLine(to: CGPoint(x: r.x, y: r.y + r.height)); closeSubpath()
    }
}

/// Keeps the state CoreGraphics would keep and hands every shape to Direct2D. y points up, as on a Mac.
final class CGContext {
    enum Cap { case butt, round }
    enum Join { case miter, round }

    private struct State {
        var m: HostMatrix, fill = CGColor(gray: 0, alpha: 1), stroke = CGColor(gray: 0, alpha: 1), alpha: Float = 1
        var width = 1.0, round = false, clips = 0, shadow: (offset: CGSize, blur: Double, colour: CGColor)?
    }
    private var state: State, saved: [State] = [], path = CGMutablePath()

    /// A square of `side` pixels with the origin in its middle.
    init(side: Int, scale: Float) { state = State(m: HostMatrix(m: (scale, 0, 0, -scale, Float(side) / 2, Float(side) / 2))) }

    private func faded(_ c: CGColor) -> HostColour { var k = c.c; k.a *= state.alpha; return k }
    private func with(_ body: (UnsafePointer<HostMatrix>) -> Void) { withUnsafePointer(to: state.m, body) }

    func saveGState() { saved.append(state); state.clips = 0 }
    func restoreGState() {
        for _ in 0..<state.clips { host_unclip() }
        state = saved.removeLast()
    }
    func setFillColor(_ c: CGColor) { state.fill = c }
    func setStrokeColor(_ c: CGColor) { state.stroke = c }
    func setAlpha(_ a: Double) { state.alpha = Float(a) }
    func setLineWidth(_ w: Double) { state.width = w }
    func setLineCap(_ c: Cap) { state.round = c == .round }
    func setLineJoin(_ j: Join) { if j == .round { state.round = true } }
    func setShadow(offset: CGSize, blur: Double, color: CGColor) { state.shadow = (offset, blur, color) }

    private func concat(_ a: Float, _ b: Float, _ c: Float, _ d: Float, _ x: Float, _ y: Float) {
        let m = state.m.m
        state.m.m = (a * m.0 + b * m.2, a * m.1 + b * m.3, c * m.0 + d * m.2, c * m.1 + d * m.3, x * m.0 + y * m.2 + m.4, x * m.1 + y * m.3 + m.5)
    }
    func translateBy(x: Double, y: Double) { concat(1, 0, 0, 1, Float(x), Float(y)) }
    func scaleBy(x: Double, y: Double) { concat(Float(x), 0, 0, Float(y), 0, 0) }
    func rotate(by a: Double) { let c = Float(cos(a)), s = Float(sin(a)); concat(c, s, -s, c, 0, 0) }

    func addPath(_ p: CGMutablePath) { path.addPath(p) }
    func addEllipse(in r: CGRect) { path.addEllipse(in: r) }
    private func take() -> [Float] { defer { path = CGMutablePath() }; return path.run }

    func fillPath() { fill(take()) }
    private func fill(_ run: [Float]) { var c = faded(state.fill); with { host_fill(run, Int32(run.count), $0, &c) } }
    func strokePath() {
        let run = take(); var c = faded(state.stroke)
        with { host_stroke(run, Int32(run.count), $0, &c, Float(state.width), state.round ? 1 : 0) }
    }
    func clip() { let run = take(); with { host_clip(run, Int32(run.count), $0) }; state.clips += 1 }
    func clip(to r: CGRect) { let p = CGMutablePath(); p.addRect(r); with { host_clip(p.run, Int32(p.run.count), $0) }; state.clips += 1 }
    func fill(_ r: CGRect) { let p = CGMutablePath(); p.addRect(r); fill(p.run) }
    func fillEllipse(in r: CGRect) {
        if let s = state.shadow {
            // CoreGraphics measures a shadow in pixels of the picture, whatever the scale
            var c = s.colour.c; let px = Double(abs(state.m.m.0))
            with { host_glow(Float(r.x + r.width / 2 + s.offset.width / px), Float(r.y + r.height / 2 + s.offset.height / px), Float(r.width / 2), Float(s.blur / px), $0, &c) }
        }
        let p = CGMutablePath(); p.addEllipse(in: r); fill(p.run)
    }

    fileprivate func text(_ s: [UInt16], size: Double, outline: Double) {
        var ink = Effects.ink.c, paper = Effects.paper.c
        with { host_text(s, Float(size), $0, &ink, Float(outline), &paper, state.alpha) }
    }
}

final class Label {
    private let text: [UInt16], size: Double
    init(_ text: String, size: Double) { self.text = Array(text.utf16) + [0]; self.size = size }
    static func zed(size: Double) -> Label { Label("z", size: size) }
    func draw(_ c: CGContext, outline: Double) { c.text(text, size: size, outline: outline) }
}
