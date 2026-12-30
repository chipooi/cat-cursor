/// Command-line pictures and measurements used while tuning the cat; never runs in the app itself.
enum Lab {
    /// A session for the real Brain, played by a script.
    struct Clip { var name: String; var length: Float; var shots: Int; var script: (Float, inout Senses) -> Void; var setup: (Brain) -> Void = { _ in } }

    static var clips: [Clip] {
        func go(_ vx: Float, _ vy: Float) -> (Float, inout Senses) -> Void { { t, s in s.mouse = SIMD2(vx, vy) * t } }
        func press(_ p: Brain.Paw) -> (Float, inout Senses) -> Void {
            { t, s in
                let on = t > 0.1 && t < 0.3
                if p == .left { s.left = on } else if p == .right { s.right = on } else { s.middle = on }
                if t > 0.1, t <= 0.1 + 1 / 60 { s.pressed = [p] }
            }
        }
        return [
            Clip(name: "stalk left", length: 1.6, shots: 16, script: go(-85, 0)),
            Clip(name: "walk left", length: 1.0, shots: 16, script: go(-190, 0)),
            Clip(name: "trot left", length: 0.8, shots: 8, script: go(-420, 0)),
            Clip(name: "turn", length: 1.0, shots: 16, script: { t, s in s.mouse.x = t < 0.4 ? -500 * t : -200 + 500 * (t - 0.4) }),
            Clip(name: "small fix", length: 1.6, shots: 24, script: { t, s in s.mouse.x = -300 * clamp(t, 0, 0.5) + 14 * smooth(0.7, 0.9, t) }),
            Clip(name: "desk", length: 8, shots: 64, script: { t, s in s.mouse = deskMouse(t) }),
            Clip(name: "walk down-right", length: 1.2, shots: 8, script: go(160, -120)),
            Clip(name: "walk up", length: 1.2, shots: 8, script: go(0, 220)),
            Clip(name: "run right", length: 0.8, shots: 16, script: go(1300, 0)),
            Clip(name: "left click", length: 0.6, shots: 8, script: press(.left)),
            Clip(name: "right click", length: 0.6, shots: 8, script: press(.right)),
            Clip(name: "middle click", length: 0.6, shots: 8, script: press(.both)),
            Clip(name: "drag", length: 1.2, shots: 8, script: { t, s in
                s.left = t > 0.1; if t > 0.1, t <= 0.1 + 1 / 60 { s.pressed = [.left] }; s.mouse = SIMD2(-max(0, t - 0.2) * 300, 0) }),
            Clip(name: "scroll", length: 1.1, shots: 8, script: { t, s in if t > 0.1, t < 0.8 { s.scroll = -6 } }),
            Clip(name: "volume", length: 1.4, shots: 8, script: { t, s in if t > 0.1, t <= 0.1 + 1 / 60 { s.volumeChanged = true } }),
            Clip(name: "shake gently", length: 3.2, shots: 8, script: { t, s in s.mouse.x = t < 1.2 ? 45 * sin(t * 18) : 0 }),
            Clip(name: "shake hard", length: 5.2, shots: 16, script: { t, s in s.mouse.x = t < 0.9 ? 140 * sin(t * 30) : 0 }),
            Clip(name: "text", length: 1.0, shots: 8, script: { t, s in s.overText = true }),
            Clip(name: "loading", length: 2.0, shots: 8, script: { t, s in s.loading = true }),
            Clip(name: "reach out", length: 2.6, shots: 16, script: { _, _ in }, setup: { b in for _ in 0..<570 { _ = b.step(1 / 60, Senses()) } }),
            Clip(name: "laser", length: 1.6, shots: 32, script: { t, s in s.mouse.x = 620 * smooth(0.05, 0.42, t) }),
            Clip(name: "laser down-left", length: 1.6, shots: 32, script: { t, s in s.mouse = SIMD2(-420, -260) * smooth(0.05, 0.42, t) }),
            Clip(name: "watch", length: 2.4, shots: 24, script: { t, s in s.mouse = SIMD2(9 * sin(t * 4), 6 * cos(t * 4)) }, setup: { b in for _ in 0..<60 { _ = b.step(1 / 60, Senses()) } }),
            Clip(name: "settle", length: 1.6, shots: 16, script: { _, _ in }, setup: { b in for _ in 0..<208 { _ = b.step(1 / 60, Senses()) } }),
            Clip(name: "startle", length: 0.8, shots: 16, script: { t, s in s.mouse.x = t > 0.1 ? 40 * min(t - 0.1, 0.1) : 0 }, setup: { b in b.settle(.sleep); for _ in 0..<240 { _ = b.step(1 / 60, Senses()) } }),
            Clip(name: "swipe", length: 0.45, shots: 24, script: { t, s in s.left = t > 0.03 && t < 0.2; if t > 0.02, t <= 0.02 + 1 / 60 { s.pressed = [.left] } }),
            Clip(name: "rest", length: 46, shots: 16, script: { _, _ in }),
            Clip(name: "wake + stretch", length: 5, shots: 16, script: { t, s in s.mouse.x = t > 0.1 ? min(t - 0.1, 0.3) * 300 : 0 }, setup: { $0.settle(.sleep) }),
        ]
    }

    static func play(_ clip: Clip, fps: Float, unit: Float, look: Look = .tiantian, each: (Int, Float, Picture) -> Void) {
        let b = Brain(unit: unit, seed: 7); clip.setup(b)
        var s = Senses(); _ = b.step(1 / 60, s)
        for i in 0..<Int(clip.length * fps) {
            let t = Float(i) / fps
            s.pressed = []; s.scroll = 0; s.volumeChanged = false
            clip.script(t, &s)
            var p = b.step(1 / fps, s); p.look = look
            each(i, t, p)
        }
    }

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

    /// Every session in numbers. The same code has to give the same cat on every system; this shows it does.
    static func trace() -> String {
        var out = ""
        for clip in clips {
            play(clip, fps: 60, unit: 1.5) { i, _, p in
                guard i % (clip.length > 10 ? 15 : 3) == 0 else { return }
                let f = Frame(p, size: 405, perUnit: 1.5), s = f.scene, d = f.deco
                var row: [Float] = [p.yaw, p.offset.x, p.offset.y, p.pose.headYaw, p.pose.headPitch, p.pose.eyes, p.pose.tailLift]
                for v in [s.hip, s.chest, s.headPos, s.headZ, s.ear.0, s.leg.2, s.leg.11, s.tail.8, s.origin] { row += [v.x, v.y, v.z] }
                row += [d.spot.x, d.spot.y, d.spot.w, d.shadowSize.x, Float(p.dust.count), p.dust.last?.x ?? 0, p.dust.last?.z ?? 0, p.yarnAngle ?? 0, Float(f.slate ?? 0)]
                out += clip.name + "|\(i)|" + row.map { "\($0)" }.joined(separator: " ") + "\n"
            }
        }
        return out
    }
}
