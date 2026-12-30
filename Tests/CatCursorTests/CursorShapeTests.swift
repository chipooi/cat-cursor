import AppKit
import XCTest
@testable import CatCursor

final class CursorShapeTests: XCTestCase {
    @MainActor func testOnlyOrdinaryArrowIsReplaced() {
        _ = NSApplication.shared
        XCTAssertTrue(CursorShape.isArrow(.arrow))
        let copy = NSCursor(image: NSCursor.arrow.image, hotSpot: NSCursor.arrow.hotSpot)
        XCTAssertTrue(CursorShape.isArrow(copy))
        for other: NSCursor in [.iBeam, .iBeamCursorForVerticalLayout, .pointingHand, .openHand,
                                .closedHand, .resizeLeftRight, .resizeUpDown, .crosshair,
                                .dragCopy, .dragLink, .operationNotAllowed, .disappearingItem] {
            XCTAssertFalse(CursorShape.isArrow(other), "\(other)")
        }
        XCTAssertFalse(CursorShape.isArrow(nil))
    }

    @MainActor func testCursorChangesAndFallback() {
        _ = NSApplication.shared
        var cache = CursorCache(), reads = 0
        func check(_ seed: Int32?, _ now: Double, _ shape: NSCursor?) -> Bool {
            cache.isArrow(seed: seed, now: now) { reads += 1; return shape }
        }
        XCTAssertTrue(check(1, 0, .arrow))
        for i in 1...100 { XCTAssertTrue(check(1, Double(i)/120, .arrow)) }
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(check(2, 0.85, .pointingHand))
        XCTAssertFalse(check(3, 0.86, .iBeam))
        XCTAssertTrue(check(4, 0.87, .arrow))
        XCTAssertFalse(check(5, 0.88, nil))
        XCTAssertTrue(check(5, 0.95, .arrow))
        XCTAssertFalse(check(nil, 1, .crosshair))
        XCTAssertTrue(check(nil, 1.05, .arrow))
    }

    func testSlowingDownOrReadingNeverFadesTheCat() {
        let b = Brain(unit: 1.15)
        var s = Senses()
        for speed: Float in [250, 30, 0, 0] {
            for _ in 0..<600 {
                s.mouse.x += speed / 60
                let p = b.step(1/60, s)
                XCTAssertEqual(p.alpha, 1)
                XCTAssertEqual(p.dot.style, .dot)
            }
        }
        s.scroll = 4
        XCTAssertEqual(b.step(1/60, s).alpha, 1)
    }
}
