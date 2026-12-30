/// One finished picture: where the cat is and what floats around it.
/// Positions are in cat units from the hot spot, y up.
struct Picture {
    var look = Look.tiantian
    var pose = Pose()
    var yaw: Float = -0.9
    var trail = Trail()
    var offset = SIMD2<Float>(0, 0)
    var alpha: Float = 1
    var shadow = Shadow()
    var dust: [SIMD4<Float>] = []        // centre, radius, alpha; at most six
    var dot = Dot()
    /// Rarer things (bubble, hearts, yarn …) are drawn with paths, only while present.
    enum EffectRegion { case full, centre, sleep(SIMD2<Float>) }
    var effectRegion: EffectRegion = .full
    var yarnAngle: Float?
    var extras: ((CGContext) -> Void)?

    struct Shadow { var length: Float = 21, width: Float = 15, strength: Float = 1 }
    struct Dot { var style: DotStyle = .hidden; var squash: Float = 0; var covered = false }
}

/// Mirrors `Deco` in the shader.
struct Deco {
    var view = SIMD4<Float>(), paper = SIMD4<Float>(), shadow = SIMD4<Float>(), shadowSize = SIMD4<Float>(), spot = SIMD4<Float>()
    var dust: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero)
    var box = SIMD4<Float>(), effects = SIMD4<Float>()
}

/// Everything the graphics card needs for one picture, worked out the same way on every system.
struct Frame {
    /// Side of the window in cat units: room for a dot that has got well away from the cat.
    static let span: Float = 270
    /// Trace pixels per screen pixel.
    static let ss = 2
    /// Side of the square the cat is traced into, in trace pixels.
    static func tile(size: Int, perUnit: Float) -> Int { min(size * ss, Int((104 * perUnit * Float(ss)).rounded(.up))) }

    let scene: Scene, deco: Deco
    /// Side of the tile for the drawn effects in pixels, and how far its middle is from that of the window.
    private(set) var slate: Int?, shift = SIMD2<Float>.zero

    /// `size` is the side of the square window, `perUnit` its pixels per cat unit.
    init(_ pic: Picture, size: Int, perUnit: Float, paper: SIMD4<Float> = .zero) {
        let ss = Self.ss, tile = Self.tile(size: size, perUnit: perUnit)
        let k = perUnit * Float(ss), mid = Float(size * ss) / 2, full = Float(size * ss)
        // keep lines readable when the cat is small
        var (s, low, high) = Rig.scene(pic.pose, yaw: pic.yaw, trail: pic.trail, look: pic.look, least: SIMD2(1.3, 2.6) / perUnit)
        s.view = SIMD4(k, mid + pic.offset.x * k, mid - pic.offset.y * k, Float(ss))
        s.edge.w = pic.alpha
        // only the box around the cat is traced
        func snap(_ v: Float) -> Float { min(max((v / Float(ss)).rounded(.down) * Float(ss), 0), full) }
        let x0 = snap(s.view.y + low.x * k), y0 = snap(s.view.z - high.y * k)
        s.area = SIMD4(x0, y0, min(snap(s.view.y + high.x * k) + Float(ss), full, x0 + Float(tile)), min(snap(s.view.z - low.y * k) + Float(ss), full, y0 + Float(tile)))

        var d = Deco()
        d.view = SIMD4(perUnit, Float(size) / 2, Float(size) / 2, 0); d.paper = paper
        d.shadow = SIMD4(pic.offset.x + 3, pic.offset.y - 0.5, cos(pic.yaw - .pi / 2), sin(pic.yaw - .pi / 2))
        d.shadowSize = SIMD4(pic.shadow.length, pic.shadow.width, pic.shadow.strength, Camera.sinP)
        let q = pic.dot.squash
        d.spot = SIMD4(pic.dot.style == .dot ? 1 : pic.dot.style == .beam ? 2 : 0, 1 + 0.45 * q, 1 - 0.5 * q, pic.dot.covered ? 1 : 0)
        withUnsafeMutableBytes(of: &d.dust) { raw in
            let to = raw.bindMemory(to: SIMD4<Float>.self)
            for (i, v) in pic.dust.suffix(6).enumerated() { to[i] = v }
        }
        if pic.yarnAngle != nil || pic.extras != nil {
            let centre: SIMD2<Float>, radius: Float
            switch pic.effectRegion {
            // Keep the native raster origin on very small 1× targets. At this scale
            // rebasing CoreGraphics paths can alter the antialiasing of fine threads.
            case .centre: centre = .zero; radius = perUnit < 1.5 ? Float(size) : 22
            case .sleep(let location): centre = location; radius = 32
            case .full: centre = .zero; radius = Float(size)
            }
            let side = min(size, 2 * Int((radius * perUnit).rounded(.up)) + size % 2)
            let half = Float(size - side) / 2
            shift = simd_clamp((centre * perUnit).rounded(.toNearestOrAwayFromZero), SIMD2(repeating: -half), SIMD2(repeating: half))
            let x = half + shift.x, y = half - shift.y
            d.effects = SIMD4(x, y, x + Float(side), y + Float(side))
            d.view.w = 1
            slate = side
        }

        // cat, shadow, dust and dot; the rest of the window stays clear
        var lo = simd_min(simd_min(low + pic.offset, pic.offset - 25), SIMD2(-12, -12)), hi = simd_max(simd_max(high + pic.offset, pic.offset + 28), SIMD2(12, 12))
        for v in pic.dust { lo = simd_min(lo, SIMD2(v.x, v.y) - v.z - 1); hi = simd_max(hi, SIMD2(v.x, v.y) + v.z + 1) }
        d.box = SIMD4(lo.x, -hi.y, hi.x, -lo.y) * perUnit + Float(size) / 2
        if slate != nil {
            d.box.x = min(d.box.x, d.effects.x); d.box.y = min(d.box.y, d.effects.y)
            d.box.z = max(d.box.z, d.effects.z); d.box.w = max(d.box.w, d.effects.w)
        }
        scene = s; deco = d
    }
}
