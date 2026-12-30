import Foundation
import simd

/// Mirrors `Scene` in the shader.
struct Scene {
    var view = SIMD4<Float>()
    var right = SIMD4<Float>(), up = SIMD4<Float>(), dir = SIMD4<Float>(), origin = SIMD4<Float>()
    var light = SIMD4<Float>()
    var hip = SIMD4<Float>(), spine = SIMD4<Float>(), chest = SIMD4<Float>()
    var headPos = SIMD4<Float>(), headX = SIMD4<Float>(), headY = SIMD4<Float>(), headZ = SIMD4<Float>()
    var ear: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    var leg: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
              SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    var paw: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var tail: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
               SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    var face = SIMD4<Float>(), gaze = SIMD4<Float>(), edge = SIMD4<Float>(), area = SIMD4<Float>()
    var ball: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
               SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
}

private func rx(_ a: Float) -> simd_float3x3 {
    simd_float3x3(SIMD3(1, 0, 0), SIMD3(0, cos(a), sin(a)), SIMD3(0, -sin(a), cos(a)))
}
private func ry(_ a: Float) -> simd_float3x3 {
    simd_float3x3(SIMD3(cos(a), 0, -sin(a)), SIMD3(0, 1, 0), SIMD3(sin(a), 0, cos(a)))
}
private func rz(_ a: Float) -> simd_float3x3 {
    simd_float3x3(SIMD3(cos(a), sin(a), 0), SIMD3(-sin(a), cos(a), 0), SIMD3(0, 0, 1))
}
private func v4(_ v: SIMD3<Float>, _ w: Float = 0) -> SIMD4<Float> { SIMD4(v, w) }

/// Which cat. They share the skeleton and every movement; `code` is what the shader sees.
enum Look: String, CaseIterable {
    case tiantian, black, calico
    var name: String { switch self { case .tiantian: "天天"; case .black: "小黑"; case .calico: "小花" } }
    var code: Float { switch self { case .tiantian: 0; case .black: 1; case .calico: 2 } }
}

enum Camera {
    /// How far the camera looks down on the desk.
    static let pitch: Float = 0.46
    static let sinP = sin(pitch), cosP = cos(pitch)
    /// World point (x right, y up, z towards the viewer) to screen units, y up.
    static func project(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2(p.x, p.y * cosP - p.z * sinP) }
}

/// How far each tail link lags behind the body, base to tip.
struct Trail { var side = SIMD8<Float>(), lift = SIMD8<Float>() }

enum Rig {
    static let tailLinks = 8, tailLength: Float = 23
    /// Size of the head against the measures in the shader.
    static let headSize: Float = 1.19
    /// The camera looks down, so the head is held up a little to show the face.
    static let restPitch: Float = -0.30

    /// Poses are written for a cat of ordinary build. This gives them their chibi proportions: a small round
    /// body on stubby legs under a big head. Paws are only moved, never scaled, so that they stay planted.
    static func build(_ p: Pose) -> Pose {
        var q = p
        func trunk(_ v: V3) -> V3 { V3(v.x * 0.85, v.y * 0.76, v.z * 0.74 + 0.8) }
        q.hip = trunk(p.hip); q.hipR *= 0.80; q.chest = trunk(p.chest); q.chestR *= 0.82
        q.bendX *= 0.78; q.bendY *= 0.78; q.shoulderL *= 0.7; q.shoulderR *= 0.7; q.axleY *= 0.76
        q.head = V3(p.head.x, p.head.y * 0.78 + 2.6, p.head.z * 0.78 + 0.6)
        for k in [\Pose.fl, \Pose.fr] { let z = p[keyPath: k].z; q[keyPath: k].z -= 1.6 * (1 - smooth(13, 23, z)); q[keyPath: k].x *= 0.94 }
        for k in [\Pose.bl, \Pose.br] { let z = p[keyPath: k].z; q[keyPath: k].z += 3.4 * (1 - smooth(-6, 6, z)); q[keyPath: k].x *= 0.90 }
        return q
    }
    /// Middle of the head in cat space.
    static func head(_ p: Pose) -> SIMD3<Float> { let q = build(p); return q.chest.simd + q.head.simd }

    /// Turns a pose into shader input. `yaw` 0 faces the viewer, +π/2 faces screen right.
    /// `least` are the smallest ink and sticker widths that stay visible at this size.
    /// Also returns the box the cat fills on screen, in units from its origin, y up.
    static func scene(_ pose: Pose, yaw: Float, trail: Trail = Trail(), look cat: Look = .tiantian, least: SIMD2<Float>) -> (Scene, low: SIMD2<Float>, high: SIMD2<Float>) {
        var s = Scene()
        let p = build(pose)

        // world = turn * (axle + squash * roll * (cat - axle)) + body
        let turn = ry(yaw + p.spin), roll = rz(p.tip) * rx(p.tumble)
        let wide = 1 / max(0.3, p.tall).squareRoot()
        let squash = simd_float3x3(diagonal: SIMD3(wide, p.tall, wide))
        let m = turn * squash * roll, inv = m.inverse
        let axle = SIMD3<Float>(0, p.axleY, 0), body = SIMD3<Float>(p.bodyX, p.bodyY, p.bodyZ)
        let shift = turn * (body + squash * axle)       // squash keeps the feet planted
        func toCat(_ w: SIMD3<Float>) -> SIMD3<Float> { inv * (w - shift) + axle }

        let right = SIMD3<Float>(1, 0, 0), up = SIMD3<Float>(0, Camera.cosP, -Camera.sinP)
        let into = -SIMD3<Float>(0, Camera.sinP, Camera.cosP)
        s.right = v4(inv * right); s.up = v4(inv * up); s.dir = v4(simd_normalize(inv * into))
        s.origin = v4(toCat(.zero))
        s.light = v4(simd_normalize(inv * simd_normalize(SIMD3<Float>(-0.35, 0.85, 0.40))))

        let hip = p.hip.simd, chest = p.chest.simd
        let black = cat == .black
        s.hip = v4(hip, p.hipR); s.chest = v4(chest, p.chestR)
        let along = simd_normalize(chest - hip), back = simd_normalize(SIMD3<Float>(0, 1, 0) - along * along.y + SIMD3(0, 0, -0.001))
        s.spine = v4((hip + chest) / 2 + back * p.bendY + SIMD3(p.bendX, 0, 0), (p.hipR + p.chestR) / 2)

        let look = ry(p.headYaw) * rx(p.headPitch + restPitch) * rz(p.headRoll)
        s.headPos = v4(chest + p.head.simd, headSize)
        s.headX = v4(look.columns.0); s.headY = v4(look.columns.1); s.headZ = v4(look.columns.2)

        let paws = [p.fl.simd, p.fr.simd, p.bl.simd, p.br.simd]
        let roots = [chest + SIMD3(4.3, -2.4 + p.shoulderL, 0.8), chest + SIMD3(-4.3, -2.4 + p.shoulderR, 0.8),
                     hip + SIMD3(4.6, -2.0, -1.0), hip + SIMD3(-4.6, -2.0, -1.0)]
        withUnsafeMutableBytes(of: &s.leg) { raw in
            let l = raw.bindMemory(to: SIMD4<Float>.self)
            for i in 0..<4 {
                let front = i < 2, a = roots[i], c = paws[i]
                let reach = simd_length(c - a), bone: Float = front ? 5.4 : 5.5
                let slack = max(0, bone * bone - reach * reach / 4).squareRoot()
                var knee = (a + c) / 2
                knee.z += (front ? -0.35 : 0.45) * slack; knee.y += 0.2 * slack
                l[i * 3] = v4(a, front ? 5.0 : 5.6)
                l[i * 3 + 1] = v4(knee, front ? 4.5 : 4.8)
                l[i * 3 + 2] = v4(c, 4.0)
            }
        }
        withUnsafeMutableBytes(of: &s.paw) { raw in
            let to = raw.bindMemory(to: SIMD4<Float>.self)
            for (i, a) in [p.toeFL, p.toeFR, p.toeBL, p.toeBR].enumerated() { to[i] = SIMD4(cos(a), sin(a), 0, 0) }
        }

        withUnsafeMutableBytes(of: &s.tail) { raw in
            let t = raw.bindMemory(to: SIMD4<Float>.self)
            let axis = simd_normalize(chest - hip)
            var at = hip - axis * (p.hipR - 2.4) + SIMD3(0, 2.6, 0)
            var lift = p.tailLift, side = p.tailSide
            let link = tailLength * p.tailLong / Float(tailLinks)
            for i in 0...tailLinks {
                let k = Float(i) / Float(tailLinks)
                t[i] = v4(at, black ? 3.1 + 0.4 * k : 3.4 + 0.7 * k)       // the black cat's is slender
                let sway = p.tailWave * sin(p.tailPhase - Float(i) * 0.55) * (0.4 + k)
                let sd = side + trail.side[min(i, 7)], lf = lift + trail.lift[min(i, 7)]
                at += link * SIMD3(sin(sd) * cos(lf), sin(lf), -cos(sd) * cos(lf))
                if p.tumble == 0 && p.tip == 0 { at.y = max(at.y, 3.9) }
                let tip = max(0, k - 0.45) / 0.55
                lift += p.tailCurl + p.tailTip * tip; side += p.tailWrap + sway + p.tailFlick * tip
            }
        }
        s.face = SIMD4(p.eyes, p.happy, p.dizzy, p.mouth)
        s.gaze = SIMD4(p.pupil, p.lookX, p.lookY, cat.code)
        s.edge = SIMD4(max(0.62, least.x), max(1.75, least.y), 2.3, 1)

        // Ears, as a centre and three axes in cat space.
        withUnsafeMutableBytes(of: &s.ear) { raw in
            let e = raw.bindMemory(to: SIMD4<Float>.self)
            for (i, side, lift) in [(0, Float(1), p.earL), (1, -1, p.earR)] {
                let folded = cat == .tiantian
                let a: Float = folded ? 0.5 - lift * 0.5 : 0.34 - lift * 0.5, b: Float = folded ? 0.30 : 0.55
                func axis(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { look * SIMD3(x * side, y, z) }
                let x = axis(cos(b) * cos(a), -cos(b) * sin(a), -sin(b))
                e[i * 4] = v4(s.headPos.xyz + (folded ? axis(9.0, 9.0, 1.4) * headSize + x * 2.4 : axis(8.2, 7.8, -0.6) * headSize))
                e[i * 4 + 1] = v4(x); e[i * 4 + 2] = v4(axis(sin(a), cos(a), 0)); e[i * 4 + 3] = v4(axis(sin(b) * cos(a), -sin(b) * sin(a), cos(b)))
            }
        }

        // Bounding balls let each ray skip the parts it cannot touch. The margin covers the
        // widest blend between parts and the sticker edge.
        let margin = max(3.2, s.edge.y + 0.8), grow = max(p.tall, wide)
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        func ball(_ points: [SIMD4<Float>]) -> SIMD4<Float> {
            var lo = points[0].xyz - points[0].w, hi = points[0].xyz + points[0].w
            for q in points { lo = simd_min(lo, q.xyz - q.w); hi = simd_max(hi, q.xyz + q.w) }
            let c = (lo + hi) / 2
            var r: Float = 0
            for q in points { r = max(r, simd_distance(q.xyz, c) + q.w) }
            let at = Camera.project(m * (c - axle) + shift), reach = r * grow + s.edge.y + 1
            low = simd_min(low, at - reach); high = simd_max(high, at + reach)
            return v4(c, r + margin)
        }
        s.ball.0 = ball([s.hip, s.spine, s.chest])
        s.ball.1 = ball([v4(s.headPos.xyz, 16.8 * headSize)])
        // a pointed ear stands 9 up from its base
        func ear(_ base: SIMD4<Float>, _ up: SIMD4<Float>) -> SIMD4<Float> { cat == .tiantian ? v4(base.xyz, 6.4) : v4(base.xyz + up.xyz * 4.2, 7.8) }
        s.ball.2 = ball([ear(s.ear.0, s.ear.2)]); s.ball.3 = ball([ear(s.ear.4, s.ear.6)])
        func paw(_ c: SIMD4<Float>) -> SIMD4<Float> { v4(c.xyz, 6.4) }
        s.ball.4 = ball([s.leg.0, s.leg.1, paw(s.leg.2)]); s.ball.5 = ball([s.leg.3, s.leg.4, paw(s.leg.5)])
        s.ball.6 = ball([s.leg.6, s.leg.7, paw(s.leg.8)]); s.ball.7 = ball([s.leg.9, s.leg.10, paw(s.leg.11)])
        s.ball.8 = ball([s.tail.0, s.tail.1, s.tail.2, s.tail.3, s.tail.4])
        s.ball.9 = ball([s.tail.4, s.tail.5, s.tail.6, s.tail.7, s.tail.8])
        return (s, low, high)
    }
}

extension SIMD4 where Scalar == Float { var xyz: SIMD3<Float> { SIMD3(x, y, z) } }
