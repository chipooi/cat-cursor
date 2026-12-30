import Foundation

/// Keep mouse sampling on every display tick. Carry fractional drawing intervals across ticks.
struct DrawClock {
    private var deadline: Double?
    private static let period = 1.0 / 60

    /// On a 120 Hz display, keep 60 fps content on one refresh phase. Aim between
    /// the two refreshes, relative to this tick. Never push a late frame's next deadline.
    static func preferredPresentation(previous: Double, next: Double) -> Double? {
        let step = next - previous
        guard abs(step - period * 0.5) < 0.0005 else { return nil }
        return next + step * 0.5
    }

    mutating func due(_ time: Double) -> Bool {
        guard let next = deadline, abs(time - next) < Self.period * 2 else {
            deadline = time + Self.period
            return true
        }
        // Tolerate display clock noise (also 59.94 Hz), but never turn 144 Hz into 72 fps.
        guard time + 0.0005 >= next else { return false }
        let late = max(0, time + 0.0005 - next)
        deadline = next + (1 + floor(late / Self.period)) * Self.period
        return true
    }
}

struct DeskInput {
    private(set) var enabled = true
    private(set) var press: Brain.Paw?
    private(set) var scroll: Float = 0
    private(set) var volume = false
    private var held = 0
    var pending: Bool { press != nil || scroll != 0 || volume }

    mutating func reset(enabled: Bool, buttons: Int) {
        self.enabled = enabled
        held = buttons
        clear()
    }

    mutating func record(_ paw: Brain.Paw) { if enabled { press = paw } }
    mutating func wheel(_ delta: Float) { if enabled { scroll += delta } }
    mutating func volumeChanged() { if enabled { volume = true } }

    // Menu events can bypass the monitors. A real mouse-down always takes precedence.
    mutating func sample(_ buttons: Int) {
        let down = buttons & ~held
        held = buttons
        guard enabled, press == nil else { return }
        if down & 4 != 0 { press = .both }
        else if down & 2 != 0 { press = .right }
        else if down & 1 != 0 { press = .left }
    }

    mutating func consume() -> Senses {
        var s = Senses()
        if let press { s.pressed = [press] }
        s.scroll = scroll
        s.volumeChanged = volume
        clear()
        return s
    }

    private mutating func clear() {
        press = nil
        scroll = 0
        volume = false
    }
}

/// Separate reasons for suspending. Unlocking the session cannot override a sleeping display.
enum Absence { case screen, lock, session }
