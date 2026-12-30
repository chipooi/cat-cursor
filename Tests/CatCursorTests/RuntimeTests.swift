import XCTest
import AppKit
import simd
@testable import CatCursor

final class RuntimeTests: XCTestCase {
    func testCadenceAtFixedRefreshRates() {
        for hz in [15, 30, 48, 60, 72, 75, 80, 90, 100, 120, 144, 165, 240] {
            var clock = DrawClock()
            var times = [Int]()
            for i in 0..<(hz * 10) where clock.due(1000 + Double(i) / Double(hz)) { times.append(i) }
            XCTAssertEqual(times.count, min(60,hz) * 10, "refresh \(hz)")
            let low = max(1,hz / 60), high = max(1,(hz + 59) / 60)
            XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { (low...high).contains($1 - $0) })
        }
    }

    func testRestartDoesNotBurstAfterSleep() {
        var clock = DrawClock()
        XCTAssertTrue(clock.due(1))
        XCTAssertFalse(clock.due(1 + 1.0 / 120))
        XCTAssertTrue(clock.due(8000))
        XCTAssertFalse(clock.due(8000 + 1.0 / 120))
        XCTAssertTrue(clock.due(8000 + 1.0 / 60))
    }

    func testPausedEventsAreDiscarded() {
        var input = DeskInput()
        input.record(.right)
        input.wheel(2)
        input.reset(enabled: false, buttons: 0)
        for _ in 0..<10000 {
            input.record(.left); input.wheel(1); input.volumeChanged()
            input.sample(0); input.sample(1)
        }
        XCTAssertFalse(input.pending)
        input.reset(enabled: true, buttons: 1)
        input.sample(1)
        let b = Brain(unit: 1.15)
        _ = b.step(1/60, input.consume())
        XCTAssertEqual(b.mode, .follow)
        input.sample(0); input.sample(1)
        _ = b.step(1/60, input.consume())
        XCTAssertEqual(b.mode, .pat)
        XCTAssertFalse(input.pending)
    }

    func testCoalescingPreservesPressAndWheel() {
        var input = DeskInput()
        input.record(.left)
        input.record(.right)
        input.sample(3)
        input.wheel(3); input.wheel(-1)
        let s = input.consume()
        XCTAssertEqual(s.pressed, [.right])
        XCTAssertEqual(s.scroll, 2)
        input.sample(3)
        XCTAssertFalse(input.pending)
    }

    func testLatestFrameWhileEncoderIsBusy() {
        let queue = LatestFrame<Int>()
        XCTAssertTrue(queue.offer(1).start)
        XCTAssertEqual(queue.next(), 1)
        XCTAssertFalse(queue.offer(2).start)
        for i in 3...1000 {
            let result = queue.offer(i)
            XCTAssertFalse(result.start)
            XCTAssertEqual(result.replaced, i - 1)
        }
        XCTAssertEqual(queue.next(), 1000)
        XCTAssertNil(queue.next())
        XCTAssertTrue(queue.offer(1001).start)
        XCTAssertEqual(queue.next(), 1001)
    }

    func testPointerGuardRequiresCurrentPresentation() {
        let h = FrameHealth()
        let ticket = h.ticket
        XCTAssertFalse(h.visible(at: 1))
        h.presented(0, ticket: ticket)
        XCTAssertFalse(h.visible(at: 1))
        h.presented(1, ticket: ticket)
        XCTAssertTrue(h.visible(at: 1.1))
        XCTAssertFalse(h.visible(at: 1.6))
        h.reset()
        h.presented(2, ticket: ticket)
        XCTAssertFalse(h.visible(at: 2.1))
        h.presented(2.1, ticket: h.ticket)
        XCTAssertTrue(h.visible(at: 2.2))
    }

    func testLongRunningClockAndWake() {
        for start in [0.0, 86400, 524288, 31536000] {
            let b = Brain(unit: 1.15, start: start)
            for _ in 0..<3600 { _ = b.step(1/60, Senses()) }
            XCTAssertEqual(b.now - start, 60, accuracy: 0.0001)
            XCTAssertEqual(b.mode, .sleep)
            for _ in 0..<610 { _ = b.step(1/15, Senses()) }
            XCTAssertEqual(b.calm, 3)
            var s = Senses(); s.mouse.x = 25
            _ = b.step(1/60, s)
            XCTAssertEqual(b.mode, .wake)
            XCTAssertEqual(b.calm, 0)
        }
    }

    func testForecastStaysOnDisplayAndStopsImmediately() {
        let bounds = NSRect(x: -1512, y: -200, width: 1512, height: 982)
        for rate in [60.0, 120.0] {
            for x in [bounds.minX, bounds.maxX-1] {
                for y in [bounds.minY+1, bounds.maxY-1] {
                    var lead = Lead()
                    let p = NSPoint(x: x, y: y)
                    for i in 0...4 {
                        let f = CGFloat(i) / 4
                        let q = NSPoint(x: f*x + (1-f)*bounds.midX, y: f*y + (1-f)*bounds.midY)
                        XCTAssertTrue(NSMouseInRect(lead.place(q, Double(i)/rate, within: bounds), bounds, false))
                    }
                    XCTAssertEqual(lead.place(p, 5/rate, within: bounds), p)
                }
            }
        }
    }
}

extension RuntimeTests {
    func testOnlyDoubleRateTicksGetAPresentationTarget() throws {
        let target = try XCTUnwrap(DrawClock.preferredPresentation(previous: 2, next: 2 + 1.0/120))
        XCTAssertEqual(target, 2 + 1.0/80, accuracy: 1e-8)
        for rate in [15.0, 30, 60, 75, 90, 100, 144, 165] {
            XCTAssertNil(DrawClock.preferredPresentation(previous: 2, next: 2 + 1/rate))
        }
    }
}

/// The dot is a laser spot: the cat never takes its eyes off it, runs after it and pounces.
final class HuntTests: XCTestCase {
    /// Plays `script` and hands every frame to `each`.
    private func play(_ b: Brain, _ seconds: Float, _ script: (Float, inout Senses) -> Void, each: (Float, CatCursor.Picture) -> Void) {
        var s = Senses()
        for i in 0..<Int(seconds * 60) { s.pressed = []; script(Float(i) / 60, &s); each(Float(i) / 60, b.step(1 / 60, s)) }
    }

    func testStaresAtADotThatRests() {
        for a in stride(from: Float(0), to: 2 * .pi, by: .pi / 8) {
            let b = Brain(unit: 1.15); var worst: Float = 0
            play(b, 30, { t, s in s.mouse = SIMD2(cos(a), sin(a)) * 400 * smooth(0, 0.5, t) }) { t, p in
                if t > 2 {
                    worst = max(worst, Lab.stray(p) ?? 180)
                    XCTAssertLessThanOrEqual(p.pose.lookY, 0, "never looks up from the dot")
                }
            }
            XCTAssertLessThan(worst, 45, "after a move towards \(a * 57.3)°")
        }
    }

    /// Wherever the dot stops, a moment later the cat has walked to a side from which its eyes can be seen.
    func testShowsItsFaceOnceTheDotRests() {
        for speed: Float in [150, 500, 2000] {
            for a in stride(from: Float(0), to: 2 * .pi, by: .pi / 8) {
                let b = Brain(unit: 1.15), time = 400 / speed
                play(b, time + 1.6, { t, s in s.mouse = SIMD2(cos(a), sin(a)) * 400 * min(1, t / time) }) { t, p in
                    if t > time + 1.4 { XCTAssertGreaterThan(cos(p.yaw + p.pose.headYaw), 0.1, "\(speed) pt/s towards \(a * 57.3)°") }
                }
            }
        }
    }

    func testHeadFollowsASmallMoveWithoutAStep() {
        let b = Brain(unit: 1.15); var before = Pose(), after = Pose(), walked: Float = 0
        var was: SIMD2<Float>?
        play(b, 2, { t, s in s.mouse.x = 9 * smooth(1, 1.2, t) }) { t, p in
            if t < 1 { before = p.pose } else { after = p.pose }
            let at = p.offset + SIMD2(9 * smooth(1, 1.2, t), 0) / 1.15
            if t > 0.9 { if let was { walked += simd_distance(at, was) }; was = at }
        }
        XCTAssertGreaterThan(abs(after.headYaw - before.headYaw), 0.08)
        XCTAssertLessThan(walked, 0.5)
    }

    func testFallsBehindAFastDotCatchesUpAndPounces() {
        for dir in [SIMD2<Float>(1, 0), SIMD2(-1, 0), SIMD2(-0.8, -0.5), SIMD2(0.8, -0.5)] {
            let b = Brain(unit: 1.15); var lag: Float = 0, modes: [Brain.Mode] = [], air: Float = 0
            play(b, 2.5, { t, s in s.mouse = dir * 700 * smooth(0.3, 0.75, t) }) { t, p in
                lag = max(lag, b.behind); if modes.last != b.mode { modes.append(b.mode) }
                air = max(air, p.pose.bodyY)
            }
            XCTAssertGreaterThan(lag, 20); XCTAssertLessThanOrEqual(lag, 53.1)
            XCTAssertEqual(modes, [.follow, .pounce, .follow], "\(dir) \(lag)")
            XCTAssertGreaterThan(air, 5)
            XCTAssertEqual(b.behind, 5, accuracy: 1.6)
        }
    }

    func testWalkingPaceEndsWithoutAPounce() {
        let b = Brain(unit: 1.15)
        play(b, 2.5, { t, s in s.mouse.x = 180 * min(t, 1.2) }) { _, _ in XCTAssertEqual(b.mode, .follow) }
    }

    /// Wherever the dot goes, the cat stays inside its window, and the legs never jump.
    func testStaysInsideTheWindow() {
        for speed: Float in [300, 1500, 6000] {
            for unit: Float in [1.15, 2.7] {
                var g = Lab.SplitMix(UInt64(speed)), at = SIMD2<Float>(0, 0), to = at
                let b = Brain(unit: unit)
                play(b, 30, { t, s in
                    if simd_distance(at, to) < speed / 30 { to = SIMD2(g.next01() - 0.5, g.next01() - 0.5) * 3000 }
                    at += simd_normalize(to - at) * speed / 60; s.mouse = at
                    s.left = Int(t * 2) % 3 == 0
                }) { _, p in
                    let (lo, hi) = Lab.extent(p), half = Float(Overlay.span) / 2
                    XCTAssertTrue(p.offset.x + lo.x > -half && p.offset.y + lo.y > -half && p.offset.x + hi.x < half && p.offset.y + hi.y < half)
                    XCTAssertTrue(p.offset.x.isFinite && p.pose.headYaw.isFinite && p.pose.headPitch.isFinite)
                }
            }
        }
    }

    func testClickLandsOnTheDotEvenInFullChase() {
        let b = Brain(unit: 1.15); var reached: Float = 999
        play(b, 1.2, { t, s in s.mouse.x = 700 * smooth(0.3, 0.75, t); s.left = t >= 0.75; if t >= 0.75, t < 0.75 + 1 / 60 { s.pressed = [.left] } }) { t, p in
            if t > 0.9, t < 1.1 {
                XCTAssertEqual(b.mode, .pat)
                let s = Lab.skeleton(p); var d = s.leg.2 - s.origin; d.w = 0
                reached = min(reached, simd_length(p.offset + SIMD2(simd_dot(d, s.right), simd_dot(d, s.up))))
            }
        }
        XCTAssertLessThan(reached, 3)
    }
}
