import AppKit
import Carbon.HIToolbox
import CoreAudio

/// Hides the real pointer while the cat stands in for it.
///
/// macOS only lets the frontmost app hide the pointer. The window server has a
/// per-connection switch that lifts this; it is private, so everything is looked up at run
/// time and the app degrades to "cat next to the normal pointer" if it ever disappears.
/// The pointer comes back by itself when the process ends, even after a crash.
final class Pointer {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias Visible = @convention(c) () -> UInt32
    private let visible: Visible?, seed: (@convention(c) () -> Int32)?, watched: (@convention(c) () -> Bool)?
    private var cache = CursorCache()
    let available: Bool
    private var depth = 0
    private(set) var wanted = false

    init() {
        let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        visible = dlsym(h, "CGCursorIsVisible").map { unsafeBitCast($0, to: Visible.self) }
        seed = dlsym(h, "CGSCurrentCursorSeed").map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }
        watched = dlsym(h, "CGSIsScreenWatcherPresent").map { unsafeBitCast($0, to: (@convention(c) () -> Bool).self) }
        if let c = dlsym(h, "_CGSDefaultConnection") ?? dlsym(h, "CGSMainConnectionID"), let s = dlsym(h, "CGSSetConnectionProperty") {
            let id = unsafeBitCast(c, to: Connection.self)()
            available = unsafeBitCast(s, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
        } else { available = false }
    }

    var isVisible: Bool { visible.map { $0() != 0 } ?? true }

    /// Something is recording or sharing the screen.
    var isWatched: Bool { watched?() ?? false }

    func isArrow(at time: Double) -> Bool {
        cache.isArrow(seed: seed?(), now: time) { NSCursor.currentSystem }
    }

    func invalidateCursor() { cache = CursorCache() }

    func hide() { wanted = true; check() }
    func show() {
        wanted = false
        while depth > 0 { CGDisplayShowCursor(CGMainDisplayID()); depth -= 1 }
    }
    /// Other software can bring the pointer back; called a few times a second.
    func check() {
        guard wanted, available, isVisible, depth < 200 else { return }
        if CGDisplayHideCursor(CGMainDisplayID()) == .success { depth += 1 }
    }
}

/// Reports output volume and mute changes.
final class VolumeWatch {
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var last: (Float, UInt32) = (-1, 0)
    private let changed: () -> Void
    private lazy var block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.look() }
    private static let volume = AudioObjectPropertySelector(0x766d_7663)      // 'vmvc', the volume the keys change

    init(_ changed: @escaping () -> Void) {
        self.changed = changed
        var a = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in self?.follow() }
        follow()
    }
    private func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private func read<T: BitwiseCopyable>(_ s: AudioObjectPropertySelector, _ value: T) -> T {
        var a = address(s), v = value, n = UInt32(MemoryLayout<T>.size)
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &a) else { return value }
        return AudioObjectGetPropertyData(device, &a, 0, nil, &n, &v) == noErr ? v : value
    }
    private func follow() {
        for s in [Self.volume, kAudioDevicePropertyMute] where device != kAudioObjectUnknown {
            var a = address(s); AudioObjectRemovePropertyListenerBlock(device, &a, .main, block)
        }
        var a = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal), n = UInt32(4)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &device)
        last = now()
        for s in [Self.volume, kAudioDevicePropertyMute] { var a = address(s); AudioObjectAddPropertyListenerBlock(device, &a, .main, block) }
    }
    private func now() -> (Float, UInt32) { (read(Self.volume, Float(-1)), read(kAudioDevicePropertyMute, UInt32(0))) }
    private func look() {
        let v = now()
        if abs(v.0 - last.0) > 0.001 || v.1 != last.1 { last = v; changed() }
    }
}

/// Moves a window by asking the window server directly. AppKit's `setFrameOrigin` does the same
/// but spends about ten times the CPU on bookkeeping, which adds up at 120 moves a second.
struct Mover {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Move = @convention(c) (Int32, UInt32, UnsafePointer<CGPoint>) -> Int32
    private let id: Int32, call: Move

    init?() {
        let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        guard let c = dlsym(h, "CGSMainConnectionID") ?? dlsym(h, "_CGSDefaultConnection"), let m = dlsym(h, "CGSMoveWindow") else { return nil }
        id = unsafeBitCast(c, to: Connection.self)(); call = unsafeBitCast(m, to: Move.self)
    }
    /// `corner` is the top left, measured downwards from the top of the main display.
    func move(_ window: Int, _ corner: CGPoint) -> Bool { var p = corner; return call(id, UInt32(window), &p) == 0 }
}

/// A window reaches the screen two refreshes after it is moved, so it always trails the hand.
/// This places it where the pointer will be a moment later. Slow, careful aiming is left exactly
/// alone, and a hand that brakes is believed at once, so the dot does not shoot past its target.
struct Lead {
    private static let ahead: CFTimeInterval = 0.010
    private var past: [(t: CFTimeInterval, p: SIMD2<Double>)] = []

    /// The result never leaves `screen`: a window pushed off it would no longer be drawn.
    mutating func place(_ mouse: NSPoint, _ now: CFTimeInterval, within screen: NSRect) -> NSPoint {
        let p = SIMD2(Double(mouse.x), Double(mouse.y))
        if let l = past.last, now <= l.t || now - l.t > 0.05 { past.removeAll(keepingCapacity: true) }
        past.append((now, p)); while now - past[0].t > 0.036 { past.removeFirst() }
        let n = past.count
        guard n >= 3 else { return mouse }
        let mid = past.reduce(0) { $0 + $1.t } / Double(n)
        var sum = SIMD2<Double>.zero, variance = 0.0
        for sample in past {
            let interval = sample.t - mid
            sum += interval * sample.p
            variance += interval * interval
        }
        guard variance > 0 else { return mouse }
        var v = sum / variance
        let newest = (p - past[n - 2].p) / max(now - past[n - 2].t, 1e-3), along = (v * newest).sum()
        if along <= 0 { return mouse }
        if (newest * newest).sum() < (v * v).sum() { v = newest }
        let speed = (v * v).sum().squareRoot(), k = min(max((speed - 80) / 320, 0), 1)
        // a pointer that is put somewhere else in one go is not a fast hand
        var step = v * Self.ahead * k * k * (3 - 2 * k)
        let far = (step * step).sum().squareRoot(); if far > 60 { step *= 60 / far }
        let q = p + step
        // AppKit unflipped display rectangles include the top, exclude the bottom.
        guard NSMouseInRect(mouse, screen, false) else { return mouse }
        return NSPoint(x: min(max(q.x, screen.minX), screen.maxX - 1), y: min(max(q.y, screen.minY + 1), screen.maxY))
    }
}

/// ⌃⌥⌘C from anywhere; needs no permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private static var action: () -> Void = {}
    init(_ action: @escaping () -> Void) {
        HotKey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in DispatchQueue.main.async { HotKey.action() }; return noErr }, 1, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x43415443, id: 1),
                            GetApplicationEventTarget(), 0, &ref)
    }
}
