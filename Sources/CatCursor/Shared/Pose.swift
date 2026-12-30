/// Three plain floats. Unlike SIMD3 it has no padding, so a Pose is a flat run of
/// Floats and two poses can be blended element by element.
struct V3 {
    var x: Float, y: Float, z: Float
    init(_ x: Float, _ y: Float, _ z: Float) { self.x = x; self.y = y; self.z = z }
    var simd: SIMD3<Float> { SIMD3(x, y, z) }
}

/// Everything that can move on the cat. Units: the standing cat is about 45 tall.
/// Cat space: +x is the cat's own left, +y is up, +z is the way it faces.
struct Pose {
    // whole body
    var bodyX: Float = 0, bodyY: Float = 0, bodyZ: Float = 0
    var spin: Float = 0          // extra turn on top of the facing direction
    var tumble: Float = 0        // head-over-heels
    var tip: Float = 0           // falling sideways
    var axleY: Float = 16        // height that tumble and tip turn around
    var tall: Float = 1          // squash and stretch

    // trunk
    var hip = V3(0, 18.2, -8.5), hipR: Float = 12
    var chest = V3(0, 18.2, 6.5), chestR: Float = 11
    var bendX: Float = 0, bendY: Float = 0       // spine curve: middle of the back pushed to the left / arched up
    var shoulderL: Float = 0, shoulderR: Float = 0   // shoulder blades sliding up past the spine

    // head, relative to the chest
    var head = V3(0, 15.5, 6.5)
    var headYaw: Float = 0, headPitch: Float = 0, headRoll: Float = 0
    var earL: Float = 0, earR: Float = 0

    // paws, in cat space: front left/right, back left/right
    var fl = V3(5.8, 3.2, 9), fr = V3(-5.8, 3.2, 9)
    var bl = V3(6.8, 3.2, -11), br = V3(-6.8, 3.2, -11)
    var toeFL: Float = 0, toeFR: Float = 0, toeBL: Float = 0, toeBR: Float = 0   // paw tilt, + = toes hang down

    // tail
    var tailLift: Float = 1.0, tailSide: Float = 0
    var tailCurl: Float = 0.06, tailWrap: Float = 0
    var tailWave: Float = 0, tailPhase: Float = 0, tailLong: Float = 1
    var tailTip: Float = 0.12, tailFlick: Float = 0     // hook at the end, sideways twitch of the tip

    // face
    var eyes: Float = 1, happy: Float = 0, dizzy: Float = 0, mouth: Float = 0
    var pupil: Float = 0.6, lookX: Float = 0, lookY: Float = 0

    /// Runs `f` over the raw floats of two poses, writing into the first.
    static func each(_ a: inout Pose, _ b: Pose, _ f: (Float, Float) -> Float) {
        withUnsafeMutableBytes(of: &a) { o in
            withUnsafeBytes(of: b) { s in
                let of = o.bindMemory(to: Float.self), sf = s.bindMemory(to: Float.self)
                for i in 0..<of.count { of[i] = f(of[i], sf[i]) }
            }
        }
    }

    static func mix(_ a: Pose, _ b: Pose, _ t: Float) -> Pose {
        if t <= 0 { return a }
        if t >= 1 { return b }
        var out = a
        withUnsafeMutableBytes(of: &out) { o in
            withUnsafeBytes(of: b) { s in
                let of = o.bindMemory(to: Float.self), sf = s.bindMemory(to: Float.self)
                for i in 0..<of.count { of[i] += (sf[i] - of[i]) * t }
            }
        }
        return out
    }
}

@inline(__always) func clamp(_ v: Float, _ a: Float = 0, _ b: Float = 1) -> Float { min(max(v, a), b) }
@inline(__always) func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float {
    let t = clamp((v - a) / (b - a)); return t * t * (3 - 2 * t)
}
@inline(__always) func fract(_ v: Float) -> Float { v - floor(v) }
/// Shortest signed angle.
func wrapAngle(_ a: Float) -> Float {
    var r = fmodf(a + .pi, 2 * .pi); if r < 0 { r += 2 * .pi }
    return r - .pi
}
/// 0 → 1 → 0 with eased ends.
func hump(_ t: Float, _ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
    smooth(a, b, t) * (1 - smooth(c, d, t))
}

/// Carries the difference between the pose on screen and a new action, with its speed, and lets
/// it die out like a damped spring. Nothing ever stops dead when the action changes, and the body
/// follows through from front to back: head first, hips later, tail last.
struct Glide {
    private var off = Pose(), vel = Pose(), rate = Pose(), live = false
    private static let zero: Pose = { var p = Pose(); Pose.each(&p, p) { _, _ in 0 }; return p }()

    init() { off = Self.zero; vel = off; rate = off }

    mutating func start(from shown: Pose, speed: Pose, to target: Pose, time: Float) {
        off = shown; Pose.each(&off, target) { $0 - $1 }
        off.spin = wrapAngle(off.spin); off.tumble = wrapAngle(off.tumble)
        let w = 5.5 / max(time, 0.02)
        Pose.each(&rate, rate) { _, _ in w }
        func slow(_ v: inout Float, _ k: Float, _ most: Float) { v = min(w * k, most) }
        slow(&rate.headYaw, 1.25, 90); slow(&rate.headPitch, 1.25, 90); slow(&rate.headRoll, 1.1, 90)
        slow(&rate.hip.x, 0.8, 60); slow(&rate.hip.y, 0.8, 60); slow(&rate.hip.z, 0.8, 60); slow(&rate.hipR, 0.8, 60); slow(&rate.bendX, 0.8, 60); slow(&rate.bendY, 0.8, 60)
        slow(&rate.bl.x, 0.85, 60); slow(&rate.bl.y, 0.85, 60); slow(&rate.bl.z, 0.85, 60); slow(&rate.br.x, 0.85, 60); slow(&rate.br.y, 0.85, 60); slow(&rate.br.z, 0.85, 60)
        slow(&rate.tailLift, 0.55, 17); slow(&rate.tailSide, 0.55, 17); slow(&rate.tailCurl, 0.55, 17); slow(&rate.tailWrap, 0.55, 17); slow(&rate.tailLong, 0.55, 17); slow(&rate.tailWave, 0.55, 17); slow(&rate.tailTip, 0.55, 17); slow(&rate.tailFlick, 0.55, 17)
        off.tailPhase = 0
        // a quick action should not inherit a wild swing
        vel = speed
        Pose.each(&vel, off) { v, o in min(max(v, -w * 0.6 * (abs(o) + 1)), w * 0.6 * (abs(o) + 1)) }
        live = true
    }
    mutating func apply(to p: Pose, _ dt: Float) -> Pose {
        guard live else { return p }
        var out = p, worst: Float = 0
        withUnsafeMutableBytes(of: &off) { o in withUnsafeMutableBytes(of: &vel) { v in withUnsafeBytes(of: rate) { r in withUnsafeMutableBytes(of: &out) { q in
            let o = o.bindMemory(to: Float.self), v = v.bindMemory(to: Float.self), r = r.bindMemory(to: Float.self), q = q.bindMemory(to: Float.self)
            for i in 0..<o.count {
                let w = r[i], e = exp(-w * dt), j = v[i] + o[i] * w
                o[i] = (o[i] + j * dt) * e; v[i] = (v[i] - j * w * dt) * e
                q[i] += o[i]; worst = max(worst, abs(o[i]), abs(v[i]) * 0.02)
            }
        } } } }
        if worst < 0.002 { live = false }
        return out
    }
    var settled: Bool { !live }
}

/// Critically damped follower: smooth in position and in speed.
struct Spring {
    var x: Float, v: Float = 0
    init(_ x: Float) { self.x = x }
    /// `damping` 1 settles without overshoot, below 1 swings past.
    mutating func follow(_ target: Float, _ rate: Float, damping: Float = 1, _ dt: Float) {
        let n = max(1, Int((dt * rate / 0.25).rounded(.up))), h = dt / Float(n)
        for _ in 0..<n { v += (rate * rate * (target - x) - 2 * damping * rate * v) * h; x += v * h }
    }
}

/// Small random numbers that come out the same everywhere for the same start.
struct SplitMix {
    private var x: UInt64
    init(_ s: UInt64) { x = s }
    mutating func next01() -> Float {
        x &+= 0x9E3779B97F4A7C15
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
    mutating func roll(_ r: ClosedRange<Float>) -> Float { r.lowerBound + (r.upperBound - r.lowerBound) * next01() }
}
