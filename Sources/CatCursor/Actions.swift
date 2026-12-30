import Foundation

let tau: Float = 2 * .pi

/// Distance from the cat's origin to the dot it is looking at.
let dotReach: Float = 27

/// How the cat is getting about. Each value runs 0…1 and they blend freely.
struct Gait {
    var stalk: Float = 0     // creeping: belly low, shoulder blades working
    var trot: Float = 0      // diagonal pairs
    var gallop: Float = 0    // bounding, the spine folding and stretching

    var duty: Float { lerp(lerp(0.66, 0.50, trot), 0.34, gallop) }
    var stride: Float { lerp(lerp(lerp(5.4, 6.4, stalk), 6.8, trot), 11, gallop) }
    /// Steps per second that keep the paws planted at `speed` (units/s), within reason.
    func pace(_ speed: Float) -> Float {
        clamp(speed * duty / (2 * stride), 0.9, lerp(lerp(2.7, 3.3, trot), 3.7, gallop))
    }
}

/// Each function answers "what does the body look like at time t".
enum Act {
    // MARK: small things that keep it alive

    static func breathe(_ p: inout Pose, _ t: Float, _ rate: Float, _ amount: Float) {
        // in quicker than out, with a rest at the bottom
        let k = fract(t * rate), b = (k < 0.4 ? smooth(0, 0.4, k) : 1 - smooth(0.4, 0.92, k)) * 2 - 1
        p.chestR += b * 0.32 * amount; p.hipR += b * 0.24 * amount
        p.head.y += b * 0.35 * amount
    }
    static func blink(_ t: Float) -> Float {
        let c = fmodf(t, 4.3)
        return 1 - hump(c, 3.80, 3.86, 3.89, 4.02)
    }
    /// The long, contented blink cats give people they trust.
    static func slowBlink(_ t: Float, _ at: Float) -> Float { 1 - hump(t, at, at + 0.5, at + 0.85, at + 1.5) }
    private static func twitch(_ t: Float, _ every: Float, _ at: Float) -> Float {
        let c = fmodf(t, every) - at
        return c < 0 ? 0 : exp(-c * 9) * sin(min(c * 34, .pi * 3))
    }
    /// The tip of the tail has a mind of its own.
    private static func tip(_ p: inout Pose, _ t: Float, _ amount: Float) {
        let c = fmodf(t, 3.4)
        p.tailFlick += (sin(t * 1.3) * 0.10 + twitch(c, 3.4, 1.7) * 0.42) * amount
    }

    static func stand(_ t: Double) -> Pose {
        var p = Pose()
        breathe(&p, Float(t.truncatingRemainder(dividingBy: 50)), 0.42, 1)
        // weight drifting from side to side
        let sway = Float(sin(t * 0.9))
        p.hip.x = sway * 0.5; p.chest.x = sway * 0.25; p.head.x = -sway * 0.2
        p.eyes = blink(Float(t.truncatingRemainder(dividingBy: 4.3))); p.pupil = 0.55
        p.tailLift = 0.95 + 0.05 * Float(sin(t * 1.1)); p.tailCurl = 0.05; p.tailTip = 0.16
        p.tailWave = 0.07; p.tailPhase = Float((t * 1.9).truncatingRemainder(dividingBy: 2 * .pi))
        p.earL += twitch(Float(t.truncatingRemainder(dividingBy: 6.1)), 6.1, 4) * 0.45
        p.earR += twitch(Float(t.truncatingRemainder(dividingBy: 7.7)), 7.7, 2.6) * 0.45
        p.tailFlick += Float(sin(t * 1.3)) * 0.10 + twitch(Float(t.truncatingRemainder(dividingBy: 3.4)), 3.4, 1.7) * 0.42
        return p
    }

    // MARK: getting about

    /// One leg over a full step: fore-aft position, height, paw tilt, and the load it carries.
    private static func leg(_ phase: Float, _ g: Gait, _ stride: Float, _ lift: Float) -> (z: Float, y: Float, toe: Float, load: Float) {
        let f = fract(phase), d = g.duty
        if f < d {
            let k = f / d
            return (lerp(stride, -stride, k), 0, 0.55 * smooth(0.72, 1, k), sin(k * .pi))
        }
        // swing: leaves and lands at the speed of the ground, so the paw never jerks
        let s = (f - d) / (1 - d), m = -2 * stride / d * (1 - d), s2 = s * s, s3 = s2 * s
        let z = (2 * s3 - 3 * s2 + 1) * -stride + (s3 - 2 * s2 + s) * m + (3 * s2 - 2 * s3) * stride + (s3 - s2) * m
        let up = sin(pow(s, 0.9) * .pi), y = up * (0.35 + 0.65 * up) * (1.1 - 0.15 * s) * lift       // peels off, sets down softly
        return (z, y, lerp(0.55, -0.12, smooth(0, 0.95, s)) + 0.75 * sin(min(1, s * 1.35) * .pi), -0.35 * sin(s * .pi))
    }

    static func blendedStride(_ phase: Float, _ gait: Gait, _ amount: Float, _ time: Double, rest: Pose) -> Pose {
        if amount <= 0 { return rest }
        let stride = move(phase, gait, time)
        return amount >= 1 ? stride : Pose.mix(rest, stride, amount)
    }

    /// Has the dot in front of it and is about to go for it: front end low, ears forward, wide eyes,
    /// the tip of the tail flicking and now and then a wiggle of the rump.
    static func watch(_ t: Double) -> Pose {
        var p = stand(t)
        let c = Float(t.truncatingRemainder(dividingBy: 3.1)), w = hump(c, 1.1, 1.3, 1.9, 2.15), s = Float(sin(t * 19)) * w
        p.chest.y -= 4.2; p.chest.z += 0.8; p.hip.y -= 0.8 - 0.9 * w
        p.hip.x += s * 1.5; p.bendX -= s * 0.8; p.bl.y += max(0, s) * 0.9; p.br.y += max(0, -s) * 0.9
        p.head.y -= 2.6; p.head.z += 2.2; p.shoulderL = 2.4 + s * 0.8; p.shoulderR = 2.4 - s * 0.8
        p.pupil = 0.78 + 0.2 * w; p.earL += 0.25; p.earR += 0.25
        p.tailLift = 0.42; p.tailCurl = 0.03; p.tailTip = 0.24; p.tailWave = 0.05
        p.tailFlick += Float(sin(t * 5.2)) * 0.22
        return p
    }

    static func move(_ ph: Float, _ g: Gait, _ t: Double) -> Pose {
        var p = stand(t)
        // Cats walk hind paw, then front paw of the same side: left hind, left front, right hind,
        // right front. Speeding up slides that into diagonal pairs, then into a bounding gallop.
        func when(_ walk: Float, _ trot: Float, _ gallop: Float) -> Float { lerp(lerp(walk, trot, g.trot), gallop, g.gallop) }
        let lift = lerp(lerp(lerp(3.3, 4.6, g.stalk), 4.4, g.trot), 6.4, g.gallop)
        let oFL = when(0.25, 0.50, 0.52), oFR = when(0.75, 1.0, 0.64), oBL = when(0, 0, 0), oBR = when(0.5, 0.5, 0.11)
        let fl = leg(ph - oFL, g, g.stride, lift), fr = leg(ph - oFR, g, g.stride, lift)
        let bl = leg(ph - oBL, g, g.stride, lift * 0.85), br = leg(ph - oBR, g, g.stride, lift * 0.85)
        // hind paws step into the prints of the front ones
        let narrow = lerp(1.0, 0.72, max(g.stalk, g.gallop * 0.6))
        p.fl = V3(5.8 * narrow, 3.2 + fl.y, 9 + fl.z); p.fr = V3(-5.8 * narrow, 3.2 + fr.y, 9 + fr.z)
        p.bl = V3(6.8 * narrow, 3.2 + bl.y, -10 + bl.z + 2 * g.gallop); p.br = V3(-6.8 * narrow, 3.2 + br.y, -10 + br.z + 2 * g.gallop)
        p.toeFL = fl.toe; p.toeFR = fr.toe; p.toeBL = bl.toe * 0.8; p.toeBR = br.toe * 0.8

        // walking: hips and shoulders swing over whichever leg carries the weight
        let easy = 1 - g.gallop, sway = lerp(1, 0.45, g.trot) * easy
        p.hip.x = (bl.load - br.load) * 0.85 * sway; p.chest.x = (fl.load - fr.load) * 0.65 * sway
        p.bendX = -(p.hip.x - p.chest.x) * 0.5
        p.hip.y += (cos((ph - 0.33) * 2 * tau) * 0.40 - 0.3) * easy; p.chest.y += (cos((ph - 0.58) * 2 * tau) * 0.40 - 0.3) * easy
        let blade = lerp(lerp(4.2, 8.2, g.stalk), 2.6, max(g.trot, g.gallop))
        p.shoulderL = max(-1, fl.load * blade); p.shoulderR = max(-1, fr.load * blade)
        let bounce = sin(ph * 2 * tau) * 0.9 * g.trot * easy
        p.bodyY = bounce

        // creeping: everything low and level, eyes fixed on the target
        p.chest.y -= 4.0 * g.stalk; p.hip.y -= 2.6 * g.stalk
        p.head = V3(0, lerp(15.5, 11.2, g.stalk), lerp(6.5, 9.2, g.stalk)); p.headPitch = 0.06 * g.stalk
        p.pupil = lerp(0.55, 1, max(g.stalk, g.gallop * 0.8)); p.earL += 0.25 * g.stalk; p.earR += 0.25 * g.stalk
        p.eyes = lerp(p.eyes, 1, g.stalk)

        // galloping: fold, push, fly, reach
        let reach = cos((ph - 0.36) * tau), rock = sin((ph - 0.30) * tau), k = g.gallop
        p.bendY = lerp(0.2, 0.5 - reach * 3.0, k)
        p.chest.z += (1.2 + reach * 2.6) * k; p.hip.z -= reach * 2.0 * k
        p.chest.y += (-1.2 + rock * 1.7) * k; p.hip.y += (-0.6 - rock * 1.9) * k
        p.bodyY += (1.8 + cos((ph - 0.36) * 2 * tau) * 1.3) * k

        // the head stays level while the body works underneath it
        let lead = Pose()
        let hold = lerp(0.85, 0.75, k), rest = lead.chest.y - 4.0 * g.stalk - 1.2 * k
        p.head.y -= (p.chest.y - rest) * hold + bounce * 0.7 + (p.bodyY - bounce - 1.8 * k) * 0.55
        p.head.x -= p.chest.x * 0.9
        p.head.y += lerp(0, -2.2, k); p.head.z += (2.2 - reach * 1.0) * k
        p.headPitch += cos((ph - 0.1) * 2 * tau) * 0.025 * easy
        p.earL -= 0.4 * k; p.earR -= 0.4 * k

        // tail: up and hooked at a walk, level behind when creeping, streaming at a gallop
        p.tailLift = lerp(lerp(lerp(1.12, 0.10, g.stalk), 0.85, g.trot), 0.32 + rock * 0.16, k)
        p.tailCurl = lerp(lerp(0.05, 0.02, g.stalk), 0.03, k); p.tailTip = lerp(lerp(0.26, 0.22, g.stalk), 0.05, k)
        p.tailWave = lerp(lerp(0.09, 0.05, g.stalk), 0.05, k); p.tailPhase = ph * tau
        p.tailFlick = Float(sin(t * 5.5)) * 0.20 * g.stalk
        return p
    }

    // MARK: settling down

    static func sit(_ t: Float) -> Pose {
        var p = stand(Double(t))
        // rump first, then the chest rises, the front paws tidy up, and the tail comes round last
        let h = smooth(0, 0.50, t), c = smooth(0.08, 0.62, t), w = smooth(0.30, 1.25, t)
        p.hip = V3(p.hip.x * (1 - h), lerp(18.2, 12.6, h), lerp(-8.5, -5.5, h)); p.hipR += 0.9 * h
        p.chest = V3(0, lerp(18.2, 19.6, c), lerp(6.5, 2.2, c)); p.chestR -= 0.3 * c
        p.bendY = 1.6 * c
        p.head.y -= 0.6 * c; p.head.z = lerp(6.5, 4.8, c)
        let l = hump(t, 0.28, 0.38, 0.40, 0.52), r = hump(t, 0.46, 0.56, 0.58, 0.70)
        p.fl = V3(lerp(5.8, 4.4, smooth(0.28, 0.52, t)), 3.2 + 2.2 * l, lerp(9, 9.6, smooth(0.28, 0.52, t)))
        p.fr = V3(-lerp(5.8, 4.4, smooth(0.46, 0.70, t)), 3.2 + 2.2 * r, lerp(9, 9.6, smooth(0.46, 0.70, t)))
        p.toeFL = l * 0.8; p.toeFR = r * 0.8
        p.bl = V3(lerp(6.8, 10.4, h), 3.2, lerp(-11, 3.5, h)); p.br = V3(-lerp(6.8, 10.4, h), 3.2, lerp(-11, 3.5, h))
        p.tailLift = lerp(p.tailLift, -0.5, smooth(0.1, 0.7, t)); p.tailSide = 1.35 * w; p.tailCurl = lerp(0.05, 0.10, w); p.tailTip = lerp(0.16, 0.14, w)
        p.tailWrap = 0.325 * w; p.tailLong = 1 + 0.42 * w; p.tailWave = lerp(0.07, 0.03, w)
        p.tailFlick *= 0.7
        // never takes its eyes off the dot; tilts its head at it now and then
        p.headRoll = hump(t, 1.7, 1.95, 3.1, 3.45) * 0.24 - hump(t, 10.2, 10.45, 11.8, 12.15) * 0.24
        p.pupil = 0.72; p.earL += 0.15; p.earR += 0.15
        return p
    }

    /// While sitting it reaches out twice, first with one paw, then with the other.
    static let dabs: [Float] = [6, 14.5], dabTime: Float = 2.3
    static func dab(_ base: Pose, _ t: Float, side: Float, _ dot: V3) -> Pose {
        var p = base
        // leans in, holds the paw up, two quick dabs just short of the dot, thinks better of it
        let lean = hump(t, 0, 0.45, 1.65, 2.25), up = hump(t, 0.10, 0.45, 1.55, 2.1)
        let hit = hump(t, 0.72, 0.80, 0.84, 0.98) + hump(t, 1.12, 1.20, 1.24, 1.40)
        let paw = V3(dot.x + side * 1.5, 9.5 - 6.3 * hit, min(dot.z - 9 + 2.5 * hit, 24))
        func to(_ a: V3, _ b: V3, _ k: Float) -> V3 { V3(lerp(a.x, b.x, k), lerp(a.y, b.y, k), lerp(a.z, b.z, k)) }
        if side > 0 { p.fl = to(p.fl, paw, up); p.toeFL = up * (0.85 - 0.8 * hit); p.shoulderL = 4 * up }
        else { p.fr = to(p.fr, paw, up); p.toeFR = up * (0.85 - 0.8 * hit); p.shoulderR = 4 * up }
        p.chest.z += 5.2 * lean; p.chest.y -= (2.4 + 0.8 * hit) * lean; p.chest.x -= side * 1.3 * lean; p.hip.x -= side * 0.5 * lean
        p.head.z += 1.4 * lean; p.head.y -= 1.2 * lean; p.headRoll += side * 0.10 * lean
        p.pupil = lerp(p.pupil, 1, lean); p.earL += 0.12 * lean; p.earR += 0.12 * lean
        return p
    }

    static func loaf(_ t: Float) -> Pose {
        var p = sit(20)
        // elbows down, chest follows, paws fold away underneath
        let c = smooth(0, 0.75, t), h = smooth(0.15, 0.9, t), tuck = smooth(0.9, 1.7, t)
        p.hip = V3(0, lerp(12.6, 12, h), lerp(-5.5, -6, h)); p.hipR = 12.5
        p.chest = V3(0, lerp(19.6, 11.6, c), lerp(2.2, 4.5, c)); p.chestR = 11.1
        p.head = V3(0, lerp(14.9, 12.2, c), lerp(4.8, 5.4, c)); p.bendY = lerp(1.6, 1.2, c); p.headYaw = 0; p.headRoll = 0; p.lookX = 0
        let step = hump(t, 0.05, 0.25, 0.35, 0.6)
        p.fl = V3(lerp(4.4, 5.0, c), 3.2 + step * 1.4, lerp(lerp(9.6, 15, c), 11.0, tuck)); p.fr = V3(-lerp(4.4, 5.0, c), 3.2, lerp(lerp(9.6, 15, smooth(0.15, 0.8, t)), 11.0, tuck))
        p.toeFL = 0; p.toeFR = 0; p.shoulderL = 1.5 * c; p.shoulderR = 1.5 * c
        p.bl = V3(lerp(10.4, 8.5, h), 3.2, lerp(3.5, -2, h)); p.br = V3(-lerp(10.4, 8.5, h), 3.2, lerp(3.5, -2, h))
        p.tailLift = -0.45; p.tailSide = lerp(1.35, 1.40, h); p.tailCurl = 0.10; p.tailWrap = lerp(0.325, 0.345, h); p.tailLong = lerp(1.42, 1.5, h)
        p.tailFlick = 0; tip(&p, t, 0.8)
        breathe(&p, t, 0.30, 1.2)
        // fighting sleep: lids sink, the head nods, jerks back up
        let n = fmodf(t, 5.2), nod = smooth(1.4, 3.9, n) * (1 - smooth(4.0, 4.25, n))
        p.eyes = min(blink(t), lerp(0.74, 0.16, nod)); p.head.y -= nod * 2.4; p.headPitch += nod * 0.20
        return p
    }

    static func sleep(_ t: Float) -> Pose {
        var p = loaf(1.8)
        let d = smooth(0, 1.6, t)
        p.head = V3(1.2 * d, lerp(12.2, 3.2, d), lerp(5.4, 8.8, d)); p.headRoll = 0.15 * d; p.headPitch = 0.10 * d; p.headYaw = 0.10 * d
        p.chest.y -= 0.5 * d; p.bendX = -1.4 * d; p.bendY = 2.0
        p.eyes = 0.45 * (1 - smooth(0, 0.8, t)); p.mouth = 0
        breathe(&p, t, 0.23, 2.2)
        p.fl.z = lerp(11, 13.2, d); p.fr.z = lerp(11, 13.2, d)
        // dreaming
        let dream = hump(fmodf(t, 13), 7.0, 7.2, 8.6, 9.0)
        p.earL = sin(t * 23) * 0.16 * dream; p.fl.z += max(0, sin(t * 17)) * 0.9 * dream; p.tailFlick = sin(t * 9) * 0.22 * dream
        return p
    }

    /// Two-part stretch: front paws out with the rump high, then forward onto the front with a
    /// hind leg trailing.
    static let stretchTime: Float = 3.3
    static func stretch(_ t: Float) -> Pose {
        var p = stand(Double(t))
        let a = hump(t, 0.05, 0.75, 1.45, 2.05), b = hump(t, 1.75, 2.25, 2.55, 3.15)
        let shiver = sin(t * 46) * 0.16 * hump(t, 0.8, 1.0, 1.3, 1.45)
        p.chest = V3(0, 18.2 - 6.9 * a + 1.2 * b + shiver, 6.5 + 2.0 * a + 4.2 * b)
        p.hip = V3(0, 18.2 + 2.8 * a - 1.8 * b, -8.5 - 2.4 * a + 3.4 * b); p.bendY = -3.0 * a - 1.8 * b
        p.fl.z += 12.5 * a + 1.5 * b; p.fr.z += 11.5 * a + 1.5 * b; p.toeFL = -0.18 * a; p.toeFR = -0.18 * a
        p.shoulderL = 5 * a; p.shoulderR = 5 * a
        p.bl.z -= 9.5 * b; p.bl.y += 2.4 * b; p.toeBL = 1.35 * b; p.br.z += 1.5 * b
        p.head = V3(0, 15.5 - 1.8 * a + 0.8 * b, 6.5 + 0.8 * a + 1.0 * b); p.headPitch = -0.34 * a - 0.16 * b
        let yawn = hump(t, 0.55, 0.9, 1.25, 1.6)
        p.mouth = 0.95 * yawn; p.eyes = 1 - max(a, b * 0.6); p.earL = -0.5 * yawn; p.earR = -0.5 * yawn
        p.tailLift = 0.95 + 0.45 * a - 0.5 * b; p.tailCurl = 0.05 + 0.06 * a; p.tailTip = 0.16 + 0.25 * a
        return p
    }

    // MARK: hunting the dot

    /// The end of a chase: takes off with both front paws reaching, lands with one on either side of
    /// the dot, and holds it there for a moment, rump in the air.
    static let leapTime: Float = 0.25, pounceTime: Float = 0.95
    static func pounce(_ t: Float, _ dot: V3, _ time: Double) -> Pose {
        var p = stand(time)
        let k = clamp(t / leapTime), air = sin(k * .pi), reach = smooth(0, 0.6, k), land = smooth(0.8, 1.15, t / leapTime)
        let gone = smooth(0.62, pounceTime, t), hold = land * (1 - gone), thump = hump(t, 0.22, 0.27, 0.29, 0.42)
        let wiggle = Float(sin(time * 21)) * hump(t, 0.36, 0.44, 0.62, 0.78)
        p.bodyY = 8.5 * air
        let far = clamp(dot.z, 18, 25)
        func paw(_ side: Float, _ home: V3) -> V3 {
            let up = V3(side * 5.5, 13, 20), down = V3(clamp(dot.x, -4, 4) + side * 8.2, 3.2, far)
            let a = V3(lerp(home.x, up.x, reach), lerp(home.y, up.y, reach), lerp(home.z, up.z, reach))
            let q = V3(lerp(a.x, down.x, land), lerp(a.y, down.y, land), lerp(a.z, down.z, land))
            return V3(lerp(q.x, home.x, gone), lerp(q.y, home.y, gone), lerp(q.z, home.z, gone))
        }
        p.fl = paw(1, p.fl); p.fr = paw(-1, p.fr)
        p.toeFL = 0.9 * reach * (1 - land); p.toeFR = p.toeFL
        p.bl.z -= 5 * air; p.br.z -= 5 * air; p.toeBL = 1.1 * air; p.toeBR = 1.1 * air
        p.chest.y += 2.0 * air - 6.2 * hold - 1.4 * thump; p.chest.z += 2.4 * air + 5.0 * hold
        p.hip.y += -1.6 * air + 1.6 * hold; p.hip.z += 1.6 * hold; p.bendY = 1.4 * air - 1.8 * hold
        p.hip.x += wiggle * 1.6; p.bendX -= wiggle * 0.8
        p.head.y -= 0.8 * air + 1.6 * hold; p.head.z += 1.2 * hold
        p.shoulderL = 3 * hold; p.shoulderR = 3 * hold; p.tall = 1 - 0.05 * thump
        p.eyes = 1; p.pupil = 1; p.earL = 0.25 - 0.4 * air; p.earR = p.earL
        p.tailLift = lerp(0.35, 0.85, hold); p.tailTip = 0.2; p.tailFlick = Float(sin(time * 10)) * 0.32 * hold
        return p
    }

    /// One paw (side = +1 left, -1 right) or both (0) on the dot.
    /// `raise` lifts the paw, `press` puts it on the dot, `held` is how long it has been there.
    static func pat(side: Float, raise: Float, press: Float, held: Float, target: V3, t: Double) -> Pose {
        var p = stand(t)
        let k = clamp(raise + press), up = V3(0, 17.5, 20), down = target
        // while held down the paws knead a little
        let knead = smooth(0.35, 0.8, held) * press, kl = max(0, sin(held * 8)) * knead, kr = max(0, -sin(held * 8)) * knead
        func paw(_ home: V3, _ x: Float, _ knead: Float) -> V3 {
            let q = V3(lerp(home.x, home.x * 0.7 + x, raise), lerp(home.y, up.y, raise), lerp(home.z, up.z, raise))
            return V3(lerp(q.x, x + target.x, press), lerp(q.y, down.y + knead * 1.6, press), lerp(q.z, down.z - knead, press))
        }
        let toe = 1.05 * raise - 0.14 * press
        if side >= 0 { p.fl = paw(p.fl, side == 0 ? 2.8 : 0, kl); p.toeFL = toe; p.shoulderL = 5.5 * raise + 2.5 * press }
        if side <= 0 { p.fr = paw(p.fr, side == 0 ? -2.8 : 0, kr); p.toeFR = toe; p.shoulderR = 5.5 * raise + 2.5 * press }
        p.chest.y += 1.4 * raise - 3.8 * press - (kl + kr) * 0.5
        p.chest.z += -0.6 * raise + 4.6 * press                        // coils back, then goes in
        p.chest.x = -side * (1.9 * raise + 1.2 * press); p.hip.x = side * 0.9 * k
        p.hip.z += -0.4 * raise + 1.8 * press; p.hip.y += 0.8 * press; p.bendY = 1.4 * raise - 1.8 * press
        p.head = V3(side * 0.6 * k, 15.5 + 0.4 * raise - 1.4 * press, 6.5 + 0.8 * press)
        p.headPitch = 0.10 * raise + 0.32 * press; p.headRoll = side * 0.12 * k; p.headYaw = side * 0.05 * k
        p.lookY = -0.5 * k; p.pupil = lerp(0.55, 1, k)
        p.eyes = 1; p.earL = 0.28 * k; p.earR = 0.28 * k
        p.tailLift = 0.95 - 0.25 * press; p.tailTip = 0.24; p.tailFlick = Float(sin(t * 11)) * 0.34 * k
        return p
    }

    /// Chasing the yarn while something is being dragged.
    static func chase(_ ph: Float, _ g: Gait, _ moving: Float, _ t: Double) -> Pose {
        var g = g; g.stalk = 0
        var p = blendedStride(ph, g, moving, t, rest: stand(t))
        // still: crouched with the rump wiggling, ready to pounce; moving: batting left and right
        let wait = 1 - moving, wiggle = Float(sin(t * 17)) * wait
        p.chest.y -= 4.6; p.chest.z += 2.2; p.hip.y += 0.6 - 1.4 * wait; p.hip.x += wiggle * 1.5; p.bendX -= wiggle * 0.8
        p.head.y -= 1.6; p.head.z += 0.8; p.headPitch += 0.20
        let bat = ph * tau, l = max(0, sin(bat)), r = max(0, -sin(bat))
        p.fl = V3(3.8, 4 + 7.5 * l * moving, 20.5 + 1.5 * l * moving); p.fr = V3(-3.8, 4 + 7.5 * r * moving, 20.5 + 1.5 * r * moving)
        p.toeFL = 0.8 * l * moving; p.toeFR = 0.8 * r * moving; p.shoulderL = 5 * l * moving + 2; p.shoulderR = 5 * r * moving + 2
        p.pupil = 1; p.lookY = -0.4; p.eyes = 1; p.earL = 0.25; p.earR = 0.25
        p.tailLift = lerp(0.35, 0.8, moving); p.tailTip = 0.2; p.tailFlick = Float(sin(t * 9)) * 0.35
        return p
    }

    static func ball(_ angle: Float) -> Pose {
        var p = Pose()
        p.hip = V3(0, 14.0, -2.6); p.hipR = 13
        p.chest = V3(0, 14.6, 2.2); p.chestR = 12.6
        p.head = V3(0, -2.6, 1.6); p.headPitch = 0.55; p.bodyY = 3.4; p.earL = -1.7; p.earR = -1.7
        p.fl = V3(5, 5, 10.5); p.fr = V3(-5, 5, 10.5)
        p.bl = V3(6.5, 4, 3); p.br = V3(-6.5, 4, 3)
        p.tailLift = -1.2; p.tailCurl = -0.33; p.tailSide = 0.25; p.tailTip = 0
        p.eyes = 0
        p.axleY = 14.4; p.tumble = angle
        return p
    }

    // MARK: moods

    static let meowTime: Float = 1.15
    static func meow(_ t: Float) -> Pose {
        var p = stand(Double(t))
        // breath in, call, settle
        let dip = hump(t, 0, 0.07, 0.09, 0.18), e = hump(t, 0.06, 0.20, 0.70, 1.10)
        p.headPitch = 0.12 * dip - 0.36 * e; p.head.y += -0.8 * dip + 1.4 * e; p.head.z += 1.4 * e
        p.chest.y += -0.8 * dip + 0.9 * e; p.chest.z += 0.9 * e; p.chestR += 0.8 * hump(t, 0, 0.12, 0.2, 0.7); p.bendY = -0.9 * e
        p.mouth = e * (0.86 + 0.14 * sin(t * 20)); p.eyes = 1 - smooth(0.08, 0.2, t) * (1 - smooth(0.72, 0.95, t))
        p.earL = -0.3 * e; p.earR = -0.3 * e
        p.tailLift = 0.95 + 0.25 * e; p.tailTip = 0.16 + 0.3 * e
        return p
    }

    static let purrTime: Float = 2.8
    static func purr(_ t: Float) -> Pose {
        var p = stand(Double(t))
        // rubs its cheek on the air, kneads, tail quivering upright
        let e = hump(t, 0.0, 0.35, 2.2, 2.8), s = sin(t * 3.6), l = max(0, sin(t * 7.2)), r = max(0, -sin(t * 7.2))
        p.happy = e; p.eyes = 1 - smooth(0.05, 0.3, t) * (1 - smooth(2.4, 2.65, t))
        p.headRoll = s * 0.26 * e; p.headYaw = s * 0.22 * e; p.head.x = s * 1.8 * e; p.headPitch = -0.08 * e
        p.chest.x = s * 1.2 * e; p.hip.x = -s * 0.9 * e; p.bendX = s * 1.6 * e
        p.bodyX = sin(t * tau * 12) * 0.16 * e
        p.fl.y += l * 2.6 * e; p.fr.y += r * 2.6 * e; p.toeFL = l * 0.7 * e; p.toeFR = r * 0.7 * e; p.shoulderL = l * 3 * e; p.shoulderR = r * 3 * e
        p.tailLift = 0.95 + 0.40 * e; p.tailTip = 0.16 + 0.34 * e; p.tailFlick = sin(t * 30) * 0.07 * e
        return p
    }

    /// Spins, wobbles, flops on its side, lies there seeing stars, gets up and shakes it off.
    static let dizzyTime: Float = 4.0
    static func dizzy(_ t: Float, _ dir: Float) -> Pose {
        var p = stand(Double(t))
        let turn = smooth(0, 0.95, t), flop = smooth(0.92, 1.20, t) * (1 - smooth(3.0, 3.45, t))
        let bounce = max(0, sin(clamp((t - 1.20) / 0.26) * .pi)) * 1.6, reel = hump(t, 0.55, 0.8, 0.95, 1.15), shake = hump(t, 3.4, 3.5, 3.75, 3.95)
        p.spin = turn * tau * 2 * dir
        p.tip = flop * 1.42 * dir + sin(t * 13) * 0.14 * reel; p.axleY = 12.5; p.bodyY = bounce
        p.bendX = -dir * 2.4 * hump(t, 0.05, 0.3, 0.7, 1.0)
        p.dizzy = smooth(0.35, 0.6, t) * (1 - smooth(3.2, 3.4, t)); p.eyes = 1
        let w = sin(t * 5.2) * 1.4 * flop
        p.fl = V3(5.8, 3.2 + 3 * flop + w, 9 + 5 * flop); p.fr = V3(-5.8, 3.2 + 1.5 * flop - w, 9 + 7 * flop)
        p.bl = V3(6.8, 3.2 + 2 * flop - w, -11 - 4 * flop); p.br = V3(-6.8, 3.2 + 1 * flop + w, -11 - 5 * flop)
        p.toeFL = 0.7 * flop; p.toeFR = 0.7 * flop; p.toeBL = 0.7 * flop; p.toeBR = 0.7 * flop
        p.head = V3(0, lerp(15.5, 12, flop), lerp(6.5, 9, flop)); p.headRoll = sin(t * 5) * 0.16 * (1 - flop) * (1 - smooth(3.0, 3.4, t)) + sin(t * 40) * 0.30 * shake
        p.headPitch = 0.95 * flop            // chin to chest, so the face shows while lying down
        p.earL = sin(t * 40) * 0.5 * shake; p.earR = -p.earL
        p.mouth = 0.35 * flop
        p.tailLift = lerp(0.95, 0.35, flop); p.tailWave = 0.16 * flop; p.tailPhase = t * 3
        return p
    }

    /// Something is loading: sits and follows the spinner around the dot.
    static func wait(_ t: Float) -> Pose {
        var p = sit(min(t, 1.4)), a = t * 5
        a = a.truncatingRemainder(dividingBy: tau)
        p.headYaw = sin(a) * 0.17; p.headPitch = 0.17 + cos(a) * 0.06; p.headRoll = sin(a) * 0.05
        p.lookX = sin(a) * 0.7; p.lookY = -0.4 + cos(a) * 0.35; p.pupil = 0.85
        p.tailFlick = sin(t * 4) * 0.25; p.eyes = blink(t); breathe(&p, t, 0.42, 1)
        return p
    }

    /// Startled awake: back arched, tail up, a hop on stiff legs.
    static let wakeTime: Float = 0.62
    static func wake(_ t: Float) -> Pose {
        var p = stand(Double(t))
        let e = hump(t, 0.02, 0.15, 0.20, 0.40), arch = hump(t, 0, 0.10, 0.30, 0.60)
        p.bodyY = 7.5 * e; p.bendY = 5.5 * arch; p.hip.z += 1.6 * arch; p.chest.z -= 1.2 * arch
        p.toeFL = 0.9 * e; p.toeFR = 0.9 * e; p.toeBL = 0.9 * e; p.toeBR = 0.9 * e
        p.fl.z -= 1.5 * arch; p.fr.z -= 1.5 * arch; p.bl.z += 2 * arch; p.br.z += 2 * arch
        p.head.y -= 1.0 * arch; p.eyes = 1; p.pupil = lerp(0.55, 0.15, arch)
        p.tailLift = 0.95 + 0.5 * arch; p.tailTip = 0.16; p.earL = -0.55 * arch; p.earR = -0.55 * arch
        return p
    }
}
