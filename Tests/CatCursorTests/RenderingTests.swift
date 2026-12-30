import XCTest
import Metal
import simd
@testable import CatCursor

final class RenderingTests: XCTestCase {
    func testReuseOnlyWhenGeometryMatches() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
        let r = try Renderer(device: gpu, points: 230, scale: 2, unit: 1.15)
        var pic = CatCursor.Picture()
        pic.offset.x = 25
        let initial = r.image(pic).dataProvider!.data! as Data
        pic.dot.style = .dot
        let withDot = r.image(pic).dataProvider!.data! as Data
        XCTAssertNotEqual(initial, withDot)
        XCTAssertEqual(r.reused, 1)
        pic.yaw += 0.0001
        _ = r.image(pic)
        XCTAssertEqual(r.reused, 1)
    }

    /// Ears and tails differ, so whatever a cat does it has to fit the traced square and the window.
    func testEveryCatFitsInEveryMovement() throws {
        for look in Look.allCases {
            var wide = SIMD2<Float>.zero, far: Float = 0
            for clip in Lab.clips {
                let b = Brain(unit: 1.15); clip.setup(b)
                var s = Senses()
                for i in 0..<Int(clip.length * 60) {
                    s.pressed = []; s.scroll = 0; s.volumeChanged = false; clip.script(Float(i) / 60, &s)
                    let p = b.step(1 / 60, s), (_, low, high) = Rig.scene(p.pose, yaw: p.yaw, trail: p.trail, look: look, least: SIMD2(1.3, 2.6) / 1.15)
                    wide = simd_max(wide, high - low)
                    far = max(far, simd_reduce_max(simd_abs(low + p.offset)), simd_reduce_max(simd_abs(high + p.offset)))
                }
            }
            XCTAssertLessThan(max(wide.x, wide.y), 104, look.name)
            XCTAssertLessThan(far, Float(Overlay.span) / 2, look.name)
        }
    }

    /// The build only moves paws, so a planted paw stays planted, and the head is what makes it a chibi cat.
    func testBuildIsChibi() {
        let p = Act.stand(0), q = Rig.build(p), (s, low, high) = Rig.scene(p, yaw: 0, least: .zero)
        XCTAssertGreaterThan(2 * 13 * s.headPos.w, 0.6 * (s.headPos.y + 13 * s.headPos.w), "the head is more than half of the cat")
        XCTAssertLessThan(max(q.hipR, q.chestR), 10)
        XCTAssertLessThan(high.y - low.y, 80)
        for z in stride(from: Float(4), through: 12, by: 1) {
            var a = p, b = p; a.fl.z = z; b.fl.z = z + 0.5; a.bl.z = -z - 3; b.bl.z = -z - 2.5
            XCTAssertEqual(Rig.build(b).fl.z - Rig.build(a).fl.z, 0.5, accuracy: 0.02)
            XCTAssertEqual(Rig.build(b).bl.z - Rig.build(a).bl.z, 0.5, accuracy: 0.02)
        }
    }

    func testCatsLookDifferent() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
        let r = try Renderer(device: gpu, points: 310, scale: 1, unit: 1.15)
        var seen = Set<Data>()
        for look in Look.allCases {
            var pic = CatCursor.Picture(); pic.look = look; pic.offset = SIMD2(25, 20); pic.dot.style = .dot
            seen.insert(r.image(pic).dataProvider!.data! as Data)
        }
        XCTAssertEqual(seen.count, 3)
    }

    func testNativeEffectTilesAgainstFullWindow() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
        for unit: CGFloat in [1.15, 1.5, 2, 2.7] {
            for scale: CGFloat in [1, 2] {
                let r = try Renderer(device: gpu, points: 200 * unit, scale: scale, unit: unit)
                func compare(_ pic: CatCursor.Picture) {
                    var reference = pic
                    if let roll = pic.yarnAngle {
                        reference.yarnAngle = nil
                        reference.extras = { Effects.yarn($0, roll) }
                    }
                    reference.effectRegion = .full
                    let a = r.image(pic, paper: .zero).dataProvider!.data! as Data
                    let b = r.image(reference, paper: .zero).dataProvider!.data! as Data
                    XCTAssertEqual(a.count, b.count)
                    let peak = a.withUnsafeBytes { (x: UnsafeRawBufferPointer) in
                        b.withUnsafeBytes { (y: UnsafeRawBufferPointer) in
                            var delta = 0
                            for i in x.indices { delta = max(delta, abs(Int(x[i]) - Int(y[i]))) }
                            return delta
                        }
                    }
                    XCTAssertLessThanOrEqual(peak, 1, "unit \(unit), scale \(scale), \(pic.effectRegion)")
                }
                var ball = CatCursor.Picture()
                ball.effectRegion = .centre
                for angle: Float in [0, -1.93, 4.2] {
                    ball.yarnAngle = angle
                    compare(ball)
                }
                let b = Brain(unit: Float(unit))
                b.settle(.sleep)
                var s = Senses()
                for _ in 0..<60 { _ = b.step(1/15, s) }
                compare(b.step(1/15, s))
                s.pressed = [.left]
                _ = b.step(1/60, s)
                s.pressed = []
                for _ in 0..<8 { _ = b.step(1/60, s) }
                compare(b.step(1/60, s))
                s.loading = true
                compare(b.step(1/60, s))
            }
        }
    }
}
