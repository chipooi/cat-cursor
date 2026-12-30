/// What the desk looks like this frame.
struct Senses {
    var mouse = SIMD2<Float>(0, 0)          // points, y up
    var left = false, right = false, middle = false
    var pressed: [Brain.Paw] = []            // buttons that went down since last frame
    var scroll: Float = 0
    var volumeChanged = false
    var loading = false
    var overText = false
}

/// Decides what the cat does. Knows nothing about windows, so it can be driven by a script.
final class Brain {
    enum Paw { case left, right, both }
    enum Mode: Equatable { case follow, pounce, sit, loaf, sleep, stretch, wake, pat, chase, roll, meow, purr, dizzy, wait }

    /// Points per cat unit.
    var unit: Float

    private(set) var mode = Mode.follow
    private(set) var now: Double = 0
    private var turn = Spring(-0.85)
    var yaw: Float { turn.x }
    private var modeStart: Double = 0
    private var shown = Pose(), speedOfPose = Pose(), glide = Glide(), fresh: Float?
    private var effects: Effects

    private var last: SIMD2<Float>?, velocity = SIMD2<Float>(0, 0), speed: Float = 0
    private var goal: Float = -0.85, phase: Float = 0, gait = Gait(), moving: Float = 0, creeping: Float = 0
    private var stillSince: Double = 0, sleepyStretch = false
    private var offset = SIMD2<Float>(0, 0), squash: Float = 0
    private var way: Float = 1, surge = Spring(0), lean = Spring(0), lastSpeed: Float = 0, seat = SIMD2<Float>(0, 0)

    // The hunt. The dot is the laser spot; the cat has a place and a speed of its own and runs after it.
    /// From the cat to the dot, on the desk, in cat units: x to the right, y towards the viewer.
    private var to = SIMD2<Float>(0, 0)
    /// Seen from behind, the cat keeps lower on the screen so that its head does not hide the dot.
    private var rise = Spring(3)
    private var run: Float = 0, own = SIMD2<Float>(0, 0), gap: Float = 5, planted = false, heat: Float = 0
    private var round: Float?, orbit: Float = 0        // walking round the dot to a side where its face shows
    private var fast: Float = 0, lastPounce = -9.0, leapt: Float = 0
    /// How far the dot can get away from the cat before it drags the cat along.
    private static let farthest: Float = 48
    /// How far the dot is out of reach right now.
    var behind: Float { simd_length(to) - dotReach }
    /// Where the head points, as a direction on the desk, and how far it is tipped down at the dot.
    private var aim = Spring(-0.85), dip = Spring(0), heed: Float = 1
    private var whip = Spring(-0.85), bob = Spring(0.95)
    private var history: [(at: Double, side: Float, lift: Float)] = []

    private var paw = Paw.left, released: Double?, struck = false, grab = SIMD2<Float>(0, 0), grabText = false
    private var ballAngle: Float = 0, ballSpeed: Float = 0, lastScroll: Double = -9
    private var loadingUntil: Double = -1
    private var yarn: Float = 0, flopDir: Float = 1, lastHeart: Double = 0, lastZed: Double = 0, lastDust: Double = 0

    // shake detection
    private var swingSign: Float = 0, swingLength: Float = 0, swingStart: Double = 0
    private var swings: [(at: Double, length: Float, time: Float)] = []

    init(unit: Float, start: Double = 0, seed: UInt64 = .random(in: .min ... .max)) {
        self.unit = unit
        effects = Effects(seed: seed)
        now = start
        to = Self.dir(goal) * (dotReach + gap)
        modeStart = start
        stillSince = start
    }

    /// 0 needs every frame, 1 sitting still, 2 dozing, 3 may stop altogether.
    var calm: Int {
        guard now >= loadingUntil, squash <= 0, abs(whip.v) < 0.15, effects.bits.allSatisfy({ $0.kind == .zed }), glide.settled, moving < 0.02, abs(wrapAngle(Self.cheat(goal) - yaw)) < 0.01, abs(surge.v) + abs(lean.v) < 0.02, abs(aim.v) + abs(dip.v) < 0.02 else { return 0 }
        switch mode {
        case .follow: return planted ? 1 : 0
        case .sit: return t < 1.5 || Act.dabs.contains { t > $0 - 0.1 && t < $0 + Act.dabTime + 0.1 } ? 0 : 1      // sitting down, reaching out
        case .loaf: return t < 1.8 ? 0 : 1
        case .sleep: return t < 1.8 ? 0 : t > 60 && effects.bits.isEmpty ? 3 : 2          // after a while it sleeps like a stone
        default: return 0
        }
    }

    private func enter(_ m: Mode, blend time: Float) {
        fresh = time; mode = m; modeStart = now; seat = last ?? .zero
    }
    private var t: Float { Float(now - modeStart) }

    /// Skips the waiting; used by the tuning tools.
    func settle(_ m: Mode) {
        stillSince = now - (m == .sleep ? 90 : 5); enter(m, blend: 0.4)
    }

    private func startMeow() {
        if mode == .meow, t < 0.45 { return }
        enter(.meow, blend: 0.07); goal = facing(goal)
        effects.bits.removeAll { $0.kind == .bubble }
        let side: Float = goal < 0 ? 1 : -1       // bubble on the side the cat's back is on
        let head = headOnScreen(Act.stand(0), goal, SIMD2(-sin(goal) * dotReach, cos(goal) * dotReach * Camera.sinP + Self.lift(goal)))
        effects.add(.bubble, now, life: Act.meowTime + 0.25, at: head + SIMD2(side * 15, 28), size: side)
    }
    private func startPurr() { goal = facing(goal, 0.7); enter(.purr, blend: 0.15) }
    private func startDizzy() {
        enter(.dizzy, blend: 0.1)
        goal = goal < 0 ? -1.1 : 1.1
        flopDir = goal < 0 ? 1 : -1               // belly towards the viewer
        effects.bits.removeAll { $0.kind == .heart }
    }
    private func startPat(_ p: Paw) {
        paw = p; released = nil; struck = false; goal = facing(goal, 1.25)
        enter(.pat, blend: 0.045)
    }

    /// The nearest direction in which the face can be seen.
    private func facing(_ a: Float, _ lim: Float = 0.9) -> Float {
        let w = wrapAngle(a)
        if abs(w) < 0.25 { return w < 0 ? -0.4 : 0.4 }
        return clamp(w, -lim, lim)
    }

    /// Artist's licence: seen exactly from the side a cat hides half its face, so near profile it is
    /// turned a few degrees towards the viewer.
    private static func cheat(_ a: Float) -> Float { a - 0.30 * sin(a) * abs(sin(a)) }
    private static func dir(_ a: Float) -> SIMD2<Float> { SIMD2(sin(a), cos(a)) }
    private static func lift(_ a: Float) -> Float { 3 - 52 * smooth(0.28, 0.95, max(0, -cos(a))) }

    /// The dot as a paw target: a paw resting there covers it on screen.
    private func dotInCatSpace(_ lift: Float = 2.2) -> V3 {
        let x = -offset.x, z = (offset.y + lift) / Camera.sinP
        return V3(cos(yaw) * x - sin(yaw) * z, 3, sin(yaw) * x + cos(yaw) * z)
    }

    private func headOnScreen(_ p: Pose, _ a: Float, _ o: SIMD2<Float>) -> SIMD2<Float> {
        let h = Rig.head(p)
        return o + Camera.project(SIMD3(sin(a) * h.z + cos(a) * h.x, h.y, cos(a) * h.z - sin(a) * h.x))
    }

    /// The pose with head and eyes locked on the dot. The head swings round first, faster than the body
    /// can turn; the eyes make up at once for whatever the neck cannot do.
    private func watching(_ dt: Float) -> Pose {
        var p = shown
        let attention: Float
        switch mode {
        case .follow, .pounce, .sit, .pat, .chase: attention = 1
        case .loaf: attention = 0.9
        case .wake: attention = 0.8
        case .wait: attention = 0.6
        case .meow, .purr: attention = 0.3
        case .stretch: attention = 0.4
        case .sleep, .roll, .dizzy: attention = 0
        }
        heed += (attention - heed) * (1 - exp(-dt / 0.07))
        let dot = dotInCatSpace(0), nose = Rig.head(p), x = dot.x - nose.x, z = dot.z - nose.z
        let straight = yaw + atan2(x, abs(z) < 6 ? (z < 0 ? -6 : 6) : z)
        var look = Self.cheat(straight)
        // What counts is where the nose points on the screen. With the head tipped less than it should be,
        // that is a little nearer to the viewer; go most of the way.
        let at = headOnScreen(p, yaw, offset)
        if at.y > 4 {
            let slant = clamp(atan2(-at.x, at.y), -1.4, 1.4), k = tan(slant), lean = atan(k * Camera.sinP)
            let exact = asin(clamp(k * tan(dip.x) * Camera.cosP * cos(lean), -1, 1)) + lean
            look += wrapAngle(exact - look) * 0.85 * (1 - smooth(1.0, 1.4, abs(slant)))
        }
        var side = wrapAngle(look - yaw)
        // right behind its back: keep looking over the same shoulder
        let now = aim.x - yaw
        if abs(side) > 2.4, side * now < 0 { side += side < 0 ? 2 * .pi : -2 * .pi }
        let neck = clamp(side, -1.3, 1.3)
        aim.follow(yaw + neck, 45, dt)
        let head = clamp(aim.x - yaw, -1.4, 1.4)
        // Tipping the head all the way down would show the viewer nothing but its crown, so the more it
        // faces the viewer the more of the job is left to the eyes.
        let drop = atan2(nose.y + p.bodyY - 2, max(4, simd_length(SIMD2(x, z))))
        let seen = max(0, cos(yaw + head))
        dip.follow(min(drop, lerp(0.40, -0.08, seen)), 30, dt)
        p.headYaw = lerp(p.headYaw, head + p.headYaw * 0.3, heed)
        p.headPitch = lerp(p.headPitch, dip.x - Rig.restPitch + p.headPitch * 0.3, heed)
        p.headRoll += head * 0.10 * heed
        p.lookX = lerp(p.lookX, clamp(wrapAngle(straight - yaw - head) * 2, -1, 1), heed)
        p.lookY = lerp(p.lookY, -clamp((drop - dip.x) * 1.6, 0, 1.3), heed)
        return p
    }

    private func watchForShaking(_ d: SIMD2<Float>) {
        let sign: Float = d.x > 0.5 ? 1 : d.x < -0.5 ? -1 : 0
        if sign != 0, sign != swingSign {
            if swingLength > 28 { swings.append((now, swingLength, max(0.016, Float(now - swingStart)))) }
            swingSign = sign; swingLength = 0; swingStart = now
        }
        swingLength += abs(d.x)
        swings.removeAll { now - $0.at > 0.85 }
        guard swings.count >= 4, mode != .dizzy, mode != .chase, mode != .pat else { return }
        let rate = swings.reduce(0) { $0 + $1.length } / swings.reduce(0) { $0 + $1.time }
        if swings.count >= 6, rate > 1900 { swings.removeAll(); startDizzy() }
        else if swings.count >= 5, rate <= 1900, mode != .purr { startPurr() }
    }

    func step(_ dt: Float, _ s: Senses) -> Picture {
        now += Double(dt)
        let d = last.map { s.mouse - $0 } ?? .zero
        last = s.mouse
        velocity += (d / max(dt, 0.001) - velocity) * (1 - exp(-dt / 0.045))
        speed = simd_length(velocity)
        let travelled = simd_length(d)
        if travelled > 0.5 { watchForShaking(d) }

        let wasStill = now - stillSince
        if travelled > 0.5 || !s.pressed.isEmpty || s.scroll != 0 { stillSince = now }
        let still = now - stillSince

        // --- what to do -----------------------------------------------------------------------
        if let p = s.pressed.last, mode != .dizzy || t > 1.2 {
            startPat(p); grab = s.mouse; grabText = s.overText
        }
        let held = s.left || s.right || s.middle
        if mode == .pat || mode == .chase {
            if !held, released == nil { released = max(now, modeStart + (mode == .pat ? 0.15 : 0)) }
        }
        if mode == .pat, s.left, paw == .left, simd_length(s.mouse - grab) > 14 { enter(.chase, blend: 0.12) }

        if s.scroll != 0, mode != .pat, mode != .chase, mode != .dizzy {
            if mode != .roll { enter(.roll, blend: 0.10); ballAngle = 0; ballSpeed = 0 }
            ballSpeed += clamp(-s.scroll * 0.35, -6, 6); lastScroll = now
        }
        if s.volumeChanged, mode != .pat, mode != .chase { startMeow() }
        if s.loading { loadingUntil = now + 0.7 }          // long enough to be seen
        let loading = now < loadingUntil
        if loading, [.follow, .sit, .loaf, .sleep].contains(mode), speed < 60 { goal = facing(goal); enter(.wait, blend: 0.35) }

        fast = max(speed / unit, fast * exp(-dt / 0.3))
        switch mode {
        case .follow:
            // the spot is coming to rest after a real chase: the last stretch is a leap
            if !held, heat > 0.3, speed / unit < min(0.5 * fast, 520), now - lastPounce > 1.6, abs(wrapAngle(goal)) < 1.9, abs(wrapAngle(Self.cheat(goal) - yaw)) < 0.6, (6...50).contains(behind) {
                enter(.pounce, blend: 0.07); lastPounce = now; heat = 0; leapt = 0; goal = facing(goal, 1.2)
            } else if still > 3.5 { enter(.sit, blend: 0.35); goal = facing(goal) }
            else if sleepyStretch, still > 0.9 { sleepyStretch = false; goal = facing(goal); enter(.stretch, blend: 0.25) }
        case .pounce: if t > Act.pounceTime || t > 0.2 && speed > 140 { enter(.follow, blend: 0.16) }
        case .sit: if simd_length(s.mouse - seat) > 14 * unit { enter(.follow, blend: 0.14) } else if still > 21 { enter(.loaf, blend: 0.4) }
        case .loaf: if still < 0.1, speed > 25 || simd_length(s.mouse - seat) > 14 * unit { enter(.follow, blend: 0.16) } else if still > 38 { enter(.sleep, blend: 0.5) }
        case .sleep:
            if still < 0.1, travelled > 0.5 || s.scroll != 0 { enter(.wake, blend: 0.09); effects.bits.removeAll { $0.kind == .zed }; sleepyStretch = wasStill > 6 }
        case .wake: if t > Act.wakeTime { enter(.follow, blend: 0.12) }
        case .stretch: if t > Act.stretchTime || speed > 90 { enter(.follow, blend: 0.18) }
        case .pat: if let r = released, now - r > 0.2 { enter(.follow, blend: 0.12) }
        case .chase: if released != nil { enter(.follow, blend: 0.2) }
        case .roll: if now - lastScroll > 0.35 { enter(.follow, blend: 0.22) }
        case .meow: if t > Act.meowTime { enter(.follow, blend: 0.12) }
        case .purr: if t > Act.purrTime { enter(.follow, blend: 0.15) }
        case .dizzy: if t > Act.dizzyTime { enter(.follow, blend: 0.15) }
        case .wait: if !loading || speed > 120 { enter(.follow, blend: 0.3) }
        }

        // --- the hunt ------------------------------------------------------------------------------
        func ease(_ v: inout Float, _ to: Float, _ time: Float) { v += (to - v) * (1 - exp(-dt / time)) }
        let steers = [.follow, .wake, .chase, .roll, .stretch].contains(mode)
        ease(&gap, mode == .chase ? 0 : 5, 0.08)
        let hop = SIMD2(d.x, -d.y / Camera.sinP) / unit
        to += hop
        let far = max(simd_length(to), 0.01), u = far > 9 ? to / far : Self.dir(yaw), bearing = atan2(u.x, u.y), reach = dotReach + gap
        /// Moves the cat round and towards the dot, a share `k` of the way.
        func close(_ radius: Float, _ k: Float) { to = Self.dir(bearing + wrapAngle(goal - bearing) * k) * (far + (radius - far) * k) }
        // left with its face out of sight, it walks round the dot after a moment
        let hidden = mode == .follow && still > 0.35 && abs(bearing) > 1.35
        if mode == .follow, planted {
            // It has the dot where it wants it. Small moves are followed with the head alone.
            if speed > 140 || abs(far - reach) > 9 || abs(wrapAngle(Self.cheat(bearing) - yaw)) > 0.7 || hidden { planted = false }
        } else { planted = false }
        if steers, !planted {
            goal = bearing
            if hidden, round == nil, abs(far - reach) < 4 { round = goal < 0 ? -1.1 : 1.1 }
            if speed > 60 || mode != .follow { round = nil }
            var left = round.map { wrapAngle($0 - goal) } ?? 0, brisk: Float = 4.6
            // and while it runs it drifts to the far side of the dot, for the same reason
            if round == nil, mode == .follow, moving > 0.2, abs(goal) > 1.2, abs(goal) < 2.0 { left = (goal < 0 ? -1.2 : 1.2) - goal; brisk = 3 }
            ease(&orbit, clamp(left * 7, -brisk, brisk), 0.07)
            if round != nil, abs(left) < 0.03 { round = nil }
            let path = goal + orbit * dt
            if abs(orbit) > 0.05 { to = Self.dir(path) * far; goal = wrapAngle(path) }

            // sprints while the dot is far, brakes in time to stop in front of it, and never quite loses it
            let away = far - reach, most: Float = mode == .follow ? Self.farthest : 13, brake: Float = 950, soft: Float = 84
            var sprint = away > 0 ? ((2 * brake * away + soft * soft).squareRoot() - soft) / (1 - min(away / most, 0.95)) : away * 8
            sprint = min(sprint, max(450, speed / unit * 1.05))
            // it has to face the dot before it can run after it
            let miss = abs(wrapAngle(Self.cheat(goal) - yaw)), course = yaw + goal - Self.cheat(goal)
            if away > 0 { sprint *= 1 - 0.8 * smooth(0.7, 1.8, miss) }
            ease(&run, sprint, 0.04)
            to -= simd_normalize(u + Self.dir(course) * 0.45 * (1 - smooth(0.4, 1.2, miss))) * run * dt
            // a dot that is about to get lost takes the cat along, more and more so
            // (in small steps: a flick crosses the whole leash within one frame)
            let flight = max(0, simd_dot(hop, u)), steps = max(1, Int(flight / 3))
            var lead = simd_length(to) - reach - flight
            for _ in 0..<steps { lead += flight / Float(steps) * (1 - smooth(0.45, 1.05, lead / most)) }
            to -= u * (simd_length(to) - reach - lead)
            let n = simd_length(to)
            if n > reach + most { to *= (reach + most) / n }
            if mode == .follow, still > 0.05, round == nil, abs(run) < 12, abs(orbit) < 0.05, abs(n - reach) < 1.5, abs(wrapAngle(Self.cheat(goal) - yaw)) < 0.05 { planted = true }
        } else if !steers {
            run = 0; orbit = 0; round = nil
            switch mode {
            case .pounce:
                let k = smooth(0.02, Act.leapTime, t); close(dotReach, leapt >= 1 ? 1 : (k - leapt) / (1 - leapt)); leapt = k
            case .pat: close(dotReach, 1 - exp(-dt * 42))              // a click is answered with a lunge
            case .sit, .wait: if t < 0.9 { close(reach, 1 - exp(-dt * 7)) }     // then stays put and only looks
            case .loaf, .sleep: break
            default: close(reach, 1 - exp(-dt * 14))
            }
            let n = simd_length(to), most: Float = [.sit, .loaf, .sleep, .wait].contains(mode) ? 52 : 72
            if n > most { to *= most / n }
        }

        // --- direction and gait ----------------------------------------------------------------
        // the cat's own way over the desk: this is what the legs have to cover
        let ground = simd_length(own), v = simd_length(SIMD2(own.x, own.y * Camera.sinP))
        let forward = ground > 1 ? simd_dot(own, SIMD2(sin(yaw), cos(yaw))) / ground : 1
        let swing = wrapAngle(Self.cheat(goal) - yaw)
        turn.follow(turn.x + swing, mode == .pat ? 34 : steers ? lerp(16, 27, max(gait.gallop, smooth(15, 35, behind))) : 10, dt)
        if abs(turn.x) > .pi { let w = wrapAngle(turn.x) - turn.x; turn.x += w; whip.x += w; aim.x += w; for i in history.indices { history[i].side += w } }
        let turning = clamp(abs(swing) * 1.6, 0, 0.8)
        let want = max(smooth(6, 42, v), steers ? turning : 0)
        moving += (want - moving) * (1 - exp(-dt / (want > moving ? 0.05 : 0.10)))
        // a cat is about 45 units long: it walks up to two body lengths a second, trots, and gallops from six
        ease(&gait.trot, smooth(75, 160, v), 0.08); ease(&gait.gallop, smooth(230, 420, v), 0.07)
        heat = gait.gallop > 0.55 ? min(1, heat + dt * 9) : max(0, heat - dt * 1.4)
        // a dot that keeps moving slowly is being stalked
        let pace = speed / unit
        creeping = pace > 8 && pace < 78 ? creeping + dt : max(0, creeping - dt * 2.5)
        ease(&gait.stalk, smooth(0.18, 0.5, min(creeping, 0.6)) * (1 - gait.trot), 0.16)
        // a nudge backwards is answered with a step or two in reverse
        ease(&way, forward < -0.3 && abs(swing) < 1 ? -1 : 1, 0.05)
        phase = fract(phase + dt * way * gait.pace(max(ground, turning * 60)) * smooth(0, 0.25, moving))

        // --- body --------------------------------------------------------------------------------
        var p: Pose
        switch mode {
        case .follow:
            p = Act.blendedStride(phase, gait, smooth(0, 0.9, moving), now, rest: Act.watch(now))
        case .pounce: p = Act.pounce(t, dotInCatSpace(0), now)
        case .sit:
            p = Act.sit(t)
            for (i, at) in Act.dabs.enumerated() where t > at && t < at + Act.dabTime { p = Act.dab(p, t - at, side: i % 2 == 0 ? 1 : -1, dotInCatSpace(0)) }
        case .loaf: p = Act.loaf(t)
        case .sleep: p = Act.sleep(t)
        case .stretch: p = Act.stretch(t)
        case .wake: p = Act.wake(t)
        case .pat:
            let hit = smooth(0.030, 0.110, t), off = released.map { smooth(0, 0.18, Float(now - $0)) } ?? 0
            let raise = smooth(0, 0.05, t) * (1 - hit) + 0.6 * sin(off * .pi)
            let side: Float = paw == .left ? 1 : paw == .right ? -1 : 0
            p = Act.pat(side: side, raise: raise, press: hit * (1 - off), held: released == nil ? t : 0, target: dotInCatSpace(), t: now)
            if !struck, t > 0.095 { struck = true; squash = 1; effects.add(.spark, now, life: 0.30, at: SIMD2(0, -0.5)) }
        case .chase: p = Act.chase(phase, gait, clamp(moving), now)
        case .roll:
            ballSpeed *= exp(-dt * 2.6)
            ballAngle = wrapAngle(ballAngle + clamp(ballSpeed, -17, 17) * dt)
            p = Act.ball(ballAngle)
        case .meow: p = Act.meow(t)
        case .purr: p = Act.purr(t)
        case .dizzy: p = Act.dizzy(t, flopDir)
        case .wait: p = Act.wait(t)
        }
        if moving > 0.05, [.meow, .purr, .wait].contains(mode) {    // keep the feet going under other moods
            let w = Act.move(phase, gait, now), k = smooth(0, 0.9, moving)
            func m(_ a: V3, _ b: V3) -> V3 { V3(lerp(a.x, b.x, k), lerp(a.y, b.y, k), lerp(a.z, b.z, k)) }
            if mode != .wait { p.fl = m(p.fl, w.fl); p.fr = m(p.fr, w.fr); p.bl = m(p.bl, w.bl); p.br = m(p.br, w.br) }
        }
        // turning: the spine curves after the head
        let d1 = 1 / max(dt, 0.004)
        let curve = clamp(turn.v * 0.30, -3.4, 3.4)
        p.bendX -= curve; p.chest.x += curve * 0.45; p.hip.x += curve * 0.25

        // weight: pushes off with the hind legs, brakes on the front ones, banks into fast turns
        let push = (ground - lastSpeed) * d1; lastSpeed = ground
        surge.follow(steers ? clamp(push / 5000, -1, 1) : 0, 20, damping: 0.75, dt)
        lean.follow(mode == .follow ? clamp(-turn.v * ground * 0.00006, -0.20, 0.20) : 0, 16, dt)
        if mode == .follow {
            let go = max(0, surge.x), stop = max(0, -surge.x)
            p.hip.y -= 2.4 * go; p.chest.y += 1.2 * go - 2.0 * stop; p.chest.z -= 1.0 * stop; p.hip.y += 0.8 * stop
            p.head.y += -0.8 * go + 1.4 * stop; p.headPitch += -0.10 * go + 0.06 * stop
            p.fl.z += 3.2 * stop; p.fr.z += 3.2 * stop; p.bl.z += 2.0 * go; p.br.z += 2.0 * go
            p.tailLift += 0.45 * stop - 0.30 * go; p.bendY += 1.2 * go
            p.tip += lean.x; p.axleY = 3
        }

        if let time = fresh { glide.start(from: shown, speed: speedOfPose, to: p, time: time); fresh = nil }
        let next = glide.apply(to: p, dt)
        speedOfPose = next; Pose.each(&speedOfPose, shown) { ($0 - $1) * d1 }
        speedOfPose.spin = wrapAngle(next.spin - shown.spin) * d1; speedOfPose.tumble = wrapAngle(next.tumble - shown.tumble) * d1
        shown = next

        if now < 0.05 { rise.x = Self.lift(yaw) }
        rise.follow(Self.lift(yaw), 20, dt)
        let old = offset
        offset = SIMD2(-to.x, to.y * Camera.sinP + rise.x)
        let step = offset - old + d / unit
        if !history.isEmpty { own += (SIMD2(step.x, -step.y / Camera.sinP) / max(dt, 0.001) - own) * (1 - exp(-dt / 0.022)) }

        // the tail remembers where the body was a moment ago, link by link, and swings past
        whip.follow(turn.x, 17, damping: 0.42, dt); bob.follow(shown.tailLift - shown.bodyY * 0.05, 19, damping: 0.45, dt)
        history.append((now, whip.x, bob.x)); if history.count > 40 { history.removeFirst(history.count - 40) }
        var trail = Trail(), at = history.count - 1
        for i in 0..<8 {
            let when = now - Double(i) * 0.020
            while at > 0, history[at].at > when { at -= 1 }
            let a = history[at], b = history[min(at + 1, history.count - 1)]
            let k = b.at > a.at ? clamp(Float((when - a.at) / (b.at - a.at))) : 0
            trail.side[i] = clamp(turn.x - lerp(a.side, b.side, k) + speedOfPose.spin * Float(i) * 0.012, -1.5, 1.5)
            trail.lift[i] = clamp(lerp(a.lift, b.lift, k) - shown.tailLift, -0.9, 0.9)
        }
        squash = mode == .pat && struck && released == nil ? max(squash - dt * 3, 0.65) : max(0, squash - dt * 6)

        // --- bits and pieces -----------------------------------------------------------------------
        let head = headOnScreen(shown, yaw, offset)
        if mode == .purr, t < 1.9, now - lastHeart > 0.26 {
            lastHeart = now
            effects.add(.heart, now, life: 1.1, at: head + SIMD2(effects.dice.roll(-15...15), 15), drift: SIMD2(effects.dice.roll(-5...5), 18), size: effects.dice.roll(2.6...4.2))
        }
        if mode == .sleep, t > 0.8, t < 57, now - lastZed > 1.15 + 1e-6 {
            lastZed = now
            let side: Float = yaw < 0 ? 1 : -1
            effects.add(.zed, now, life: 2.6, at: head + SIMD2(side * 8, 18), drift: SIMD2(side * 11, 22), size: 13)
        }
        if mode == .follow, gait.gallop > 0.6, now - lastDust > 0.09 {
            lastDust = now
            effects.add(.dust, now, life: 0.4, at: offset + Camera.project(SIMD3(-sin(yaw) * 11, 1, -cos(yaw) * 11)), drift: SIMD2(-velocity.x, -velocity.y) * 0.006, size: effects.dice.roll(1.4...2.6))
        }
        effects.prune(now)
        yarn += (mode == .chase && !grabText ? dt / 0.10 : -dt / 0.12); yarn = clamp(yarn)
        let yarnRoll = grab.x - s.mouse.x

        // --- picture -----------------------------------------------------------------------------
        var pic = Picture(pose: watching(dt), yaw: yaw, offset: offset)
        pic.trail = trail
        pic.shadow = .init(length: mode == .roll ? 16 : 18.5, width: abs(shown.tip) > 0.6 ? 19 : 14.5, strength: clamp(1 - shown.bodyY * 0.06, 0.3, 1))
        pic.dust = effects.dust(now)
        // the dot sits on top so the aim is never lost, except under a paw
        let covered = mode == .pat && struck && (released.map { now - $0 < 0.05 } ?? true)
        pic.dot = .init(style: yarn > 0 ? .hidden : s.overText && mode != .pat ? .beam : .dot, squash: squash, covered: covered)

        let stars: Float = mode == .dizzy ? hump(t, 0.95, 1.2, 3.0, 3.3) : 0
        if yarn > 0 || loading || stars > 0.02 || effects.bits.contains(where: { $0.kind != .dust }) {
            let fx = effects, clock = now, wound = yarn > 0, roll = yarnRoll / (8 * unit)
            let centred = stars <= 0.02 && fx.bits.allSatisfy { $0.kind == .spark || $0.kind == .dust }
            if centred { pic.effectRegion = .centre }
            else if !wound && !loading && stars <= 0.02 && fx.bits.allSatisfy({ $0.kind == .zed }) {
                pic.effectRegion = .sleep(fx.zedCentre(clock))
            }
            if wound && !loading && stars <= 0.02 && fx.bits.allSatisfy({ $0.kind == .dust }) {
                pic.yarnAngle = roll
                return pic
            }
            pic.extras = { c in
                if wound { Effects.yarn(c, roll) }
                if loading { Effects.spinner(c, Float((clock * 5).truncatingRemainder(dividingBy: 2 * .pi))) }
                for i in 0..<3 where stars > 0.02 {
                    let th = Float((clock * 4.2).truncatingRemainder(dividingBy: 2 * .pi)) + Float(i) * 2.094
                    Effects.star(c, CGPoint(x: CGFloat(head.x + cos(th) * 17), y: CGFloat(head.y + 15 + sin(th) * 5)), CGFloat(3.6 * stars))
                }
                fx.drawOver(c, clock)
            }
        }
        return pic
    }
}
