import Foundation
import simd

extension Lab {
    /// How a hand really uses a mouse: a quick reach, a small correction (often backwards), a pause.
    static let desk: [(at: Float, from: SIMD2<Float>, by: SIMD2<Float>, time: Float)] = {
        var g = SplitMix(7), t: Float = 0.3, p = SIMD2<Float>(0, 0), out: [(at: Float, from: SIMD2<Float>, by: SIMD2<Float>, time: Float)] = []
        for _ in 0..<16 {
            let far = 40 * pow(18, g.next01()), a = g.next01() * 2 * .pi, d = SIMD2(cos(a), sin(a) * 0.6) * far, time = 0.22 + far / 2200
            out.append((t, p, d, time)); p += d; t += time + 0.06
            let fix = d * -(0.04 + 0.05 * g.next01()) + SIMD2(g.next01() - 0.5, g.next01() - 0.5) * 10
            out.append((t, p, fix, 0.16)); p += fix; t += 0.16 + 0.15 + g.next01() * 1.1
        }
        return out
    }()
    static func deskMouse(_ t: Float) -> SIMD2<Float> {
        guard let m = desk.last(where: { $0.at <= t }) else { return .zero }
        let s = clamp((t - m.at) / m.time); return m.from + m.by * (s * s * s * (10 - 15 * s + 6 * s * s))
    }
    struct SplitMix { var x: UInt64; init(_ s: UInt64) { x = s }
        mutating func next01() -> Float { x &+= 0x9E3779B97F4A7C15; var z = x; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24) } }

    /// Plays scripted sessions and reports how abruptly the head, hips, paws and tail tip change
    /// speed on the desk, in cat units per frame². A pop in the animation shows up as a peak.
    static func smoothness() {
        func go(_ v: Float, _ stop: Float = 9) -> (Float, inout Senses) -> Void { { t, s in s.mouse.x = -v * min(t, stop) } }
        func click(_ at: [Float]) -> (Float, inout Senses) -> Void {
            { t, s in for a in at { if t >= a, t < a + 0.12 { s.left = true }; if t >= a, t < a + 1 / 60 { s.pressed = [.left] } } }
        }
        let sessions: [(String, Float, (Float, inout Senses) -> Void)] = [
            ("creep", 3, go(60)), ("walk", 3, go(190)), ("trot", 2, go(420)), ("gallop", 2, go(1200)),
            ("walk, stop", 3, go(190, 1.5)), ("gallop, stop", 3, go(1200, 1)),
            ("turn back", 2, { t, s in s.mouse.x = 500 * abs(t - 1) }),
            ("desk work", 16, { t, s in s.mouse = deskMouse(t) }), ("small fix", 2, { t, s in s.mouse.x = -300 * clamp(t, 0, 0.5) + 14 * smooth(0.7, 0.9, t) }),
            ("dash about", 6, { t, s in s.mouse = SIMD2(cos(t * 0.9), sin(t * 0.9)) * 700 * sin(t * 5) }),
            ("circles", 3, { t, s in s.mouse = SIMD2(cos(t * 4), sin(t * 4)) * 150 }),
            ("click", 2, click([0.5])), ("clicks", 2, click([0.5, 0.75, 1.0, 1.25])),
            ("click walking", 2, { t, s in s.mouse.x = -190 * t; click([0.8])(t, &s) }),
            ("drag", 3, { t, s in s.left = t > 0.5 && t < 2; if t >= 0.5, t < 0.5 + 1 / 60 { s.pressed = [.left] }; s.mouse.x = -180 * clamp(t - 0.7, 0, 1.2) }),
            ("scroll", 3, { t, s in if t > 0.5, t < 1.2 { s.scroll = -6 } }),
            ("meow", 2.5, { t, s in s.volumeChanged = t >= 0.5 && t < 0.5 + 1 / 60 }),
            ("loading", 4, { t, s in s.loading = t > 0.5 && t < 2 }),
            ("rest", 48, { _, _ in }), ("wake", 50, { t, s in s.mouse.x = 300 * clamp(t - 44, 0, 0.4) }),
            ("dizzy", 6, { t, s in s.mouse.x = t < 0.9 ? 140 * sin(t * 30) : 0 }),
            ("purr", 5, { t, s in s.mouse.x = t < 1.2 ? 45 * sin(t * 18) : 0 }),
        ]
        let names = ["paw", "paw", "paw", "paw", "head", "hips", "tail"]
        print("session          peak  mean  slip  turned  reach  lag  off-dot  where")
        for (name, length, script) in sessions {
            let b = Brain(unit: 1.5); var s = Senses(), was: [SIMD2<Float>] = [], speed: [SIMD2<Float>] = []
            var wide: Float = 0, spun: Float = 0, yaw = b.yaw, slid: Float = 0, went: Float = 0, mouse = s.mouse, peak: Float = 0, place = "", sum: Float = 0, n: Float = 0
            var lag: Float = 0, off: [Float] = []
            _ = b.step(1 / 60, s)
            for i in 0..<Int(length * 60) {
                let t = Float(i) / 60
                s.pressed = []; s.scroll = 0; s.volumeChanged = false; s.left = false; s.loading = false; script(t, &s)
                let p = b.step(1 / 60, s), c = skeleton(p)
                func at(_ q: SIMD4<Float>) -> SIMD2<Float> {
                    let d = SIMD3(q.x - c.origin.x, q.y - c.origin.y, q.z - c.origin.z)
                    return p.offset + s.mouse / 1.5 + SIMD2(simd_dot(d, SIMD3(c.right.x, c.right.y, c.right.z)), simd_dot(d, SIMD3(c.up.x, c.up.y, c.up.z)))
                }
                let pts = [at(c.leg.2), at(c.leg.5), at(c.leg.8), at(c.leg.11), at(c.headPos), at(c.hip), at(c.tail.8)]
                let v = was.isEmpty ? [SIMD2<Float>](repeating: .zero, count: pts.count) : zip(pts, was).map { $0 - $1 }
                if !speed.isEmpty, t > 0.05 {
                    for k in 0..<pts.count {
                        let a = simd_length(v[k] - speed[k]); sum += a; n += 1
                        if a > peak { peak = a; place = "\(names[k]) at \(String(format: "%.2f", t)) s, \(b.mode)" }
                    }
                }
                let box = extent(p); wide = max(wide, abs(p.offset.x + box.0.x), abs(p.offset.x + box.1.x), abs(p.offset.y + box.0.y), abs(p.offset.y + box.1.y))
                spun += abs(wrapAngle(p.yaw - yaw)); yaw = p.yaw
                let d = (s.mouse - mouse) / 1.5; mouse = s.mouse
                for (k, y) in [p.pose.fl.y, p.pose.fr.y, p.pose.bl.y, p.pose.br.y].enumerated() where y < 3.35 && t > 0.6 { slid += simd_length(v[k]); went += simd_length(d) }
                was = pts; speed = v; lag = max(lag, b.behind); if let a = stray(p) { off.append(a) }
            }
            print(name.padding(toLength: 15, withPad: " ", startingAt: 0), String(format: "%5.2f %5.3f %4.0f%% %5.0f° %5.0f %5.0f %3.0f°/%3.0f°", peak, sum / n, went > 0 ? slid / went * 100 : 0, spun * 57.3, wide, lag, off.reduce(0, +) / Float(max(1, off.count)), off.max() ?? 0), place)
        }
    }
}

extension Lab {
    /// The box the cat fills; it has to stay within half the window, 135 units.
    static func extent(_ p: Picture) -> (SIMD2<Float>, SIMD2<Float>) { let r = Rig.scene(p.pose, yaw: p.yaw, trail: p.trail, least: .zero); return (r.low, r.high) }
    /// How many degrees the nose points past the dot on the screen, worked out from the finished picture;
    /// nil while the cat is lying on its side or rolled up.
    static func stray(_ p: Picture) -> Float? {
        guard abs(p.pose.tumble) < 0.01, abs(p.pose.tip) < 0.3 else { return nil }
        let s = skeleton(p)
        func screen(_ v: SIMD4<Float>) -> SIMD2<Float> { SIMD2(simd_dot(v, s.right), simd_dot(v, s.up)) }
        var from = s.headPos - s.origin; from.w = 0
        let to = -(p.offset + screen(from)), nose = screen(s.headZ)
        return abs(wrapAngle(atan2(to.y, to.x) - atan2(nose.y, nose.x))) * 57.3
    }
    static func skeleton(_ p: Picture) -> Scene { Rig.scene(p.pose, yaw: p.yaw, trail: p.trail, least: .zero).0 } }
