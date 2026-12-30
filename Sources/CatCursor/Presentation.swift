import Metal
import QuartzCore

/// A display tick only proves that AppKit is alive. A presented drawable proves that the
/// user can see this generation of the overlay. Late callbacks cannot revive an old window.
final class FrameHealth {
    private let lock = NSLock()
    private var generation = 0
    private var last: CFTimeInterval?

    func reset() {
        lock.withLock { generation &+= 1; last = nil }
    }
    var ticket: Int { lock.withLock { generation } }
    func presented(_ time: CFTimeInterval, ticket: Int) {
        guard time > 0 else { return }
        lock.withLock {
            if generation == ticket { last = max(last ?? 0, time) }
        }
    }
    func visible(at time: CFTimeInterval) -> Bool {
        lock.withLock { last.map { time - $0 < 0.5 } ?? false }
    }
}

/// One encoder and at most one waiting frame. A producer never waits for Metal.
/// The last dequeue and the transition to idle are atomic to avoid losing a wake-up.
final class LatestFrame<Value> {
    private let lock = NSLock()
    private var pending: Value?
    private var active = false

    func offer(_ value: Value) -> (start: Bool, replaced: Value?) {
        lock.withLock {
            let old = pending, idle = !active
            pending = value
            active = true
            return (idle, old)
        }
    }

    func next() -> Value? {
        lock.withLock {
            guard let value = pending else { active = false; return nil }
            pending = nil
            return value
        }
    }
}

final class Presentation {
    private struct Request {
        let picture: Picture
        let renderer: Renderer
        let layer: CAMetalLayer
        let probe: Probe?
        let start: CFTimeInterval
        let ticket: Int
        let target: CFTimeInterval?
    }

    let health = FrameHealth()
    private let queue = DispatchQueue(label: "local.catcursor.render", qos: .userInteractive)
    private let frames = LatestFrame<Request>()
    private var lastObserved = -Double.infinity
    private var observedTicket: Int?

    func submit(_ pic: Picture, renderer: Renderer, layer: CAMetalLayer, probe: Probe?, target: CFTimeInterval?) {
        let result = frames.offer(Request(picture: pic, renderer: renderer, layer: layer, probe: probe,
                                          start: CACurrentMediaTime(), ticket: health.ticket, target: target))
        if let old = result.replaced { old.probe?.skipped(old.start) }
        if result.start {
            queue.async { [self] in
                while let frame = frames.next() {
                    autoreleasepool { encode(frame) }
                }
            }
        }
    }

    private func encode(_ frame: Request) {
        let ticket = frame.ticket, start = frame.start, probe = frame.probe, renderer = frame.renderer
        guard health.ticket == ticket else { probe?.skipped(start); return }
        guard let drawable = frame.layer.nextDrawable() else { probe?.failed(start); return }
        guard health.ticket == ticket, drawable.texture.width == renderer.size,
              drawable.texture.height == renderer.size, CACurrentMediaTime() - start < 0.08 else {
            probe?.skipped(start)
            return
        }
        // Always observe the first frame after a transition. A 10 Hz heartbeat
        // suffices for the watchdog. The diagnostic probe observes every frame.
        if probe != nil || observedTicket != ticket || start - lastObserved >= 0.1 {
            observedTicket = ticket
            lastObserved = start
            drawable.addPresentedHandler { [health] drawable in
                let time = drawable.presentedTime
                health.presented(time, ticket: ticket)
                probe?.presented(time, decided: start)
            }
        }
        let sent = renderer.draw(frame.picture, into: drawable.texture, present: drawable,
                                 at: frame.target, failed: { probe?.failed(start) })
        if sent { probe?.submitted(start) } else { probe?.skipped(start) }
    }
}
