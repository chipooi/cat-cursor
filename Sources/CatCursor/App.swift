import AppKit
import Metal
import QuartzCore
import ServiceManagement
import simd

final class CatView: NSView {
    let metal = CAMetalLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        metal.device = MTLCreateSystemDefaultDevice(); metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false; metal.framebufferOnly = false; metal.maximumDrawableCount = 3
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer = metal; wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The transparent window that rides on the pointer. The hot spot is always its centre.
final class Overlay {
    /// Side of the window in cat units: room for a dot that has got well away from the cat.
    static let span: CGFloat = 270
    let panel: NSPanel, view: CatView
    let presentation = Presentation()
    private(set) var renderer: Renderer!
    private(set) var unit: CGFloat = 1.5

    init() {
        view = CatView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
    }

    func resize(unit: CGFloat) throws {
        self.unit = unit
        let side = (Self.span * unit).rounded()
        panel.setContentSize(NSSize(width: side, height: side))
        try rebuild(); forget(); move(to: NSEvent.mouseLocation)
    }
    /// The renderer is tied to a backing scale; a move to another display may change it.
    func rebuild() throws {
        let scale = panel.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let side = panel.frame.width
        view.metal.contentsScale = scale; view.metal.drawableSize = CGSize(width: side * scale, height: side * scale)
        if renderer == nil || renderer.size != Int((side * scale).rounded()) || renderer.perUnit != Float(unit * scale) {
            presentation.health.reset()
            renderer = try Renderer(device: view.metal.device!, points: side, scale: scale, unit: unit)
        }
    }
    private var at: NSPoint?, top: CGFloat = 0
    // AppKit refreshes these during settle on every resize and display transition.
    private var halfSide: CGFloat = 0, windowNumber = 0
    /// The screen the window is on.
    private(set) var home = NSRect.zero
    var onScreen: () -> Void = {}
    private let mover = Mover()

    /// Centres the window on a point. AppKit only hears about it when the screen changes.
    func move(to p: NSPoint) {
        if p == at { return }
        at = p
        if let mover, windowNumber > 0, NSMouseInRect(p, home, false),
           mover.move(windowNumber, CGPoint(x: p.x - halfSide, y: top - p.y - halfSide)) { return }
        settle()
    }
    /// Tells AppKit where the window really is.
    func settle() {
        guard let p = at else { return }
        halfSide = panel.frame.width / 2
        panel.setFrameOrigin(NSPoint(x: p.x - halfSide, y: p.y - halfSide))
        windowNumber = panel.windowNumber
        let was = home
        home = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }?.frame ?? .zero
        if home != was, home != .zero { onScreen() }
        top = NSScreen.screens.first?.frame.maxY ?? 0
    }
    func forget() { at = nil; home = .zero }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let prefs = UserDefaults.standard
    private let overlay = Overlay(), pointer = Pointer()
    private var brain = Brain(unit: 1.5)
    private var volume: VolumeWatch?, hotKey: HotKey?, link: CADisplayLink?, status: NSStatusItem!
    private var watchdog: Timer?, lastBeat: CFTimeInterval = 0
    private var paused = false, absences: Set<Absence> = []
    private var live: Bool { !paused && absences.isEmpty }
    private var inputMonitors: [Any] = []
    /// Set by `--live`: a scripted mouse instead of the real one.
    var probe: Probe?

    private var input = DeskInput(), launching: [pid_t: Date] = [:]
    private var lastTick: CFTimeInterval = 0, drawClock = DrawClock(), lastCheck: CFTimeInterval = 0
    private var lastMouse = NSPoint(x: -1, y: -1)
    private var native = false, look = Look.tiantian
    /// While the screen is recorded or shared the real arrow takes the place of the dot: a recording of a
    /// single window holds nothing but that window and the pointer. (Making the cat itself the pointer does
    /// not work: many apps set the arrow again on every mouse move, and the two flicker.)
    private var filmed = false, lastWatched = -Double.infinity, nextWatch = 0.0
    private var lastMotion: CFTimeInterval = 0
    private var displayFrame = NSRect.zero
    private let log = ProcessInfo.processInfo.environment["CATCURSOR_LOG"] != nil
    private var counts: [String: Int] = [:], lastLog: CFTimeInterval = 0

    private static let sizes: [(String, Double)] = [("小", 1.15), ("中", 1.5), ("大", 2.0), ("特大", 2.7)]

    func applicationDidFinishLaunching(_ n: Notification) {
        prefs.register(defaults: ["unit": 1.5, "look": Look.tiantian.rawValue])
        do { try overlay.resize(unit: probe?.unit ?? CGFloat(prefs.double(forKey: "unit"))) } catch {
            let a = NSAlert(); a.messageText = "猫咪光标无法启动"; a.informativeText = "\(error)"; a.runModal(); NSApp.terminate(nil); return
        }
        applySettings()
        if let probe {
            if ["sleep", "stopped"].contains(probe.scenario) { brain.settle(.sleep) } else if probe.scenario == "sit" { brain.settle(.sit) }
            overlay.move(to: probe.mouse(0)); overlay.panel.orderFrontRegardless()
            try? overlay.rebuild()
            startClock()
            if probe.scenario == "follow" { return }
            probe.begin(renderer: { [unowned self] in overlay.renderer })
            return
        }
        volume = VolumeWatch { [weak self] in
            guard let self, !self.native else { return }
            self.input.volumeChanged()
            self.wake()
        }
        hotKey = HotKey { [weak self] in self?.togglePause() }
        makeMenu(); watchDesk(); monitorInput(true)
        restoreOverlay()
        startClock()
        overlay.onScreen = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.overlay.home != self.displayFrame, !self.native else { return }
                self.startClock()
            }
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkClock() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }
    func applicationWillTerminate(_ n: Notification) {
        pointer.show()
        link?.invalidate()
        watchdog?.invalidate()
        monitorInput(false)
        stopWatchingMovement()
    }

    private func applySettings() {
        brain.unit = Float(overlay.unit)
        look = prefs.string(forKey: "look").flatMap(Look.init) ?? .tiantian
    }

    // MARK: desk

    private func monitorInput(_ enabled: Bool) {
        for m in inputMonitors { NSEvent.removeMonitor(m) }
        inputMonitors.removeAll()
        guard enabled else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.take($0) }) {
            inputMonitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.take($0); return $0 }) {
            inputMonitors.append(m)
        }
    }

    private func watchDesk() {
        let ws = NSWorkspace.shared.notificationCenter
        func on(_ c: NotificationCenter, _ n: Notification.Name, _ f: @escaping (Notification) -> Void) { c.addObserver(forName: n, object: nil, queue: .main, using: f) }
        func app(_ n: Notification) -> NSRunningApplication? { n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
        on(ws, NSWorkspace.willLaunchApplicationNotification) { [weak self] n in
            guard let self, self.live, !self.native, let a = app(n) else { return }
            if self.log { print("will launch", a.localizedName ?? "?", "policy", a.activationPolicy.rawValue, "pid", a.processIdentifier) }
            // the policy is not known yet at this point, so go by where the app lives
            let path = a.bundleURL?.path ?? ""
            if path.hasSuffix(".app"), !path.contains("/Library/"), !path.contains(".app/") { self.launching[a.processIdentifier] = Date(); self.wake() }
        }
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            on(ws, n) { [weak self] n in
                guard let self, self.live, !self.native, let a = app(n) else { return }
                if self.log { print(n.name.rawValue, a.localizedName ?? "?", "policy", a.activationPolicy.rawValue) }
                self.launching[a.processIdentifier] = nil
            }
        }
        on(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] _ in
            self?.pointer.invalidateCursor()
            self?.wake()
        }
        // never leave the lock screen or another user's session without a pointer
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in self?.setAway(.session, true) }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in self?.setAway(.session, false) }
        on(ws, NSWorkspace.screensDidSleepNotification) { [weak self] _ in self?.setAway(.screen, true) }
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] _ in self?.setAway(.screen, false) }
        let dn = DistributedNotificationCenter.default()
        dn.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.setAway(.lock, true) }
        dn.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.setAway(.lock, false) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.live else { return }
            self.overlay.presentation.health.reset()
            self.overlay.forget(); self.overlay.move(to: NSEvent.mouseLocation)
            self.set(.full); self.startClock()
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: overlay.panel, queue: .main) { [weak self] _ in try? self?.overlay.rebuild() }
    }

    private func take(_ e: NSEvent) {
        guard live, !native else { return }
        switch e.type {
        case .leftMouseDown: input.record(.left); note("left")
        case .rightMouseDown: input.record(.right); note("right")
        case .otherMouseDown: input.record(.both); note("other")
        case .scrollWheel: input.wheel(Float(e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 10)); note("scroll")
        default: break
        }
        wake()
    }
    private func note(_ s: String) { if log { counts[s, default: 0] += 1 } }

    private func setAway(_ reason: Absence, _ value: Bool) {
        let wasLive = live
        if value { absences.insert(reason) } else { absences.remove(reason) }
        if wasLive != live { refresh() }
    }

    @objc private func togglePause() { paused.toggle(); refresh() }

    private func refresh() {
        if !live { input.reset(enabled: false, buttons: 0) }
        launching.removeAll()
        monitorInput(live)
        overlay.presentation.health.reset()
        pointer.show()
        if live {
            lastTick = 0
            restoreOverlay()
            set(.full)
            startClock()
        } else {
            set(.stopped)
            stopWatchingMovement()
            overlay.panel.orderOut(nil)
        }
        status.button?.appearsDisabled = paused
    }

    private func restoreOverlay() {
        pointer.invalidateCursor()
        native = !pointer.isArrow(at: CACurrentMediaTime())
        input.reset(enabled: !native, buttons: NSEvent.pressedMouseButtons)
        if native { overlay.panel.orderOut(nil); return }
        overlay.forget()
        overlay.move(to: NSEvent.mouseLocation)
        overlay.panel.orderFrontRegardless()
    }

    /// Swapping the entire window also removes the dot, shadow and any effects.
    /// Do not hide the system pointer again until a new frame is actually visible.
    private func setNative(_ value: Bool, mouse: NSPoint, buttons: Int) {
        native = value
        input.reset(enabled: !value, buttons: buttons)
        launching.removeAll()
        overlay.presentation.health.reset()
        pointer.show()
        if log { print("native=\(native)") }
        if value {
            overlay.panel.orderOut(nil)
        } else {
            // Never replay a click, drag or velocity from the app under the cursor.
            brain = Brain(unit: Float(overlay.unit))
            applySettings()
            lastTick = 0
            drawClock = DrawClock()
            lead = Lead()
            overlay.forget()
            overlay.move(to: mouse)
            overlay.panel.orderFrontRegardless()
            set(.full)
        }
    }

    /// Follows recordings: at once when one starts, a second late when it ends, so that a series of
    /// screenshots does not switch back and forth.
    private func watchForRecording(_ now: CFTimeInterval) {
        guard now >= nextWatch else { return }
        nextWatch = now + 0.1
        if pointer.isWatched { lastWatched = now }
        let value = now - lastWatched < 1
        if value != filmed { setFilmed(value) }
    }
    private func setFilmed(_ value: Bool) {
        guard value != filmed else { return }
        filmed = value
        if log { print("filmed=\(filmed)") }
        if value { pointer.show() }       // `tick` hides it again afterwards
    }

    // MARK: pacing

    /// Moving: every display refresh. Resting: a slow tick. Long asleep: nothing at all.
    private enum Pace { case full, sitting, sleeping, stopped }
    private var pace = Pace.full
    private var watcher: Any?, lead = Lead()

    /// The refresh clock belongs to a screen, not to the window: a window's own clock stops for good
    /// when the window is covered or pushed off the screen.
    private func startClock() {
        guard live else { return }
        lead = Lead()
        drawClock = DrawClock()
        let p = probe?.mouse(0) ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        link?.invalidate()
        displayFrame = screen.frame
        link = screen.displayLink(target: self, selector: #selector(tick))
        applyPace(); link?.add(to: .main, forMode: .common)
        lastBeat = CACurrentMediaTime()
    }
    private func checkClock() {
        guard live else { return }
        let now = CACurrentMediaTime()
        if pace == .stopped {
            // The app under a stationary pointer can change its shape, and a recording can start or end.
            if !pointer.isArrow(at: now) || pointer.isWatched != filmed { wake() }
            return
        }
        if !overlay.presentation.health.visible(at: now) { pointer.show() }
        guard now - lastBeat > 0.6 else { return }
        pointer.show()
        overlay.presentation.health.reset()
        overlay.forget()
        overlay.move(to: NSEvent.mouseLocation)
        startClock()
    }

    private func stopWatchingMovement() {
        if let watcher { NSEvent.removeMonitor(watcher); self.watcher = nil }
    }

    private func set(_ p: Pace) {
        guard p != pace else { return }
        pace = p
        applyPace()
        if p != .full && !native { overlay.settle() }
        watchdog?.fireDate = live ? Date(timeIntervalSinceNow: 0.5) : .distantFuture
        // while the tick is slow, the first mouse movement has to wake the cat at once
        if p == .full || !live { stopWatchingMovement() }
        else if watcher == nil, probe == nil {
            watcher = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] _ in self?.wake() }
        }
    }
    private func applyPace() {
        switch pace {
        case .full: link?.preferredFrameRateRange = .default
        case .sitting: link?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        case .sleeping: link?.preferredFrameRateRange = CAFrameRateRange(minimum: 12, maximum: 20, preferred: 15)
        case .stopped: break
        }
        link?.isPaused = pace == .stopped
    }
    private func wake() {
        guard pace != .full, live else { return }
        if pace == .stopped {
            lastTick = 0; lastBeat = CACurrentMediaTime(); lastCheck = lastBeat
            drawClock = DrawClock()
        }
        set(.full)
        if probe == nil && !native { overlay.move(to: NSEvent.mouseLocation) }
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard live, l === link, probe?.finished != true else { return }
        let now = l.targetTimestamp, mouse = probe?.mouse(l.timestamp) ?? NSEvent.mouseLocation, buttons = probe == nil ? NSEvent.pressedMouseButtons : 0
        probe?.ticks += 1
        lastBeat = CACurrentMediaTime()
        let moved = mouse != lastMouse
        if probe == nil {
            watchForRecording(lastBeat)
            let wantsNative = !pointer.isArrow(at: lastBeat)
            if wantsNative != native { setNative(wantsNative, mouse: mouse, buttons: buttons) }
            if native {
                if moved { lastMotion = lastBeat }
                lastMouse = mouse
                set(lastBeat - lastMotion < 0.12 ? .full : .sleeping)
                return
            }
        }
        let health = overlay.presentation.health
        if probe == nil, !filmed, !pointer.wanted, health.visible(at: lastBeat) { pointer.hide() }
        if moved || pace == .full {
            overlay.move(to: lead.place(mouse, l.timestamp, within: overlay.home))
        }
        probe?.moved(tick: l.timestamp, entered: lastBeat)
        input.sample(buttons)
        if now - lastCheck > 0.1 {
            lastCheck = now
            if probe == nil {
                if health.visible(at: lastBeat) { pointer.check() } else { pointer.show() }
            }
            for (pid, started) in launching where started.timeIntervalSinceNow <= -12 {
                launching[pid] = nil
            }
        }
        let busy = moved || buttons != 0 || input.pending || !launching.isEmpty
        lastMouse = mouse
        let calm = busy ? 0 : brain.calm
        // After a screen change, resume or settings update, paint a fresh frame before
        // going dormant. If the global movement monitor is unavailable, keep polling.
        if calm == 3, lastTick != 0, health.visible(at: lastBeat), watcher != nil || probe != nil {
            set(.stopped)
            return
        }
        set(calm >= 2 ? .sleeping : calm == 1 ? .sitting : .full)
        guard drawClock.due(now) else { return }

        var s = input.consume()
        s.mouse = SIMD2(Float(mouse.x), Float(mouse.y))
        s.left = buttons & 1 != 0; s.right = buttons & 2 != 0; s.middle = buttons & 4 != 0
        s.loading = !launching.isEmpty
        probe?.applyButtons(to: &s)
        let dt = lastTick == 0 ? 1.0 / 60 : min(max(now - lastTick, 0.001), 0.1); lastTick = now
        var pic = brain.step(Float(dt), s); pic.look = look
        if filmed, pointer.isVisible { pic.dot.style = .hidden }      // not while typing: macOS puts the arrow away then
        if probe?.scenario == "follow" { pic.alpha = 0; pic.dot.style = .hidden; pic.extras = { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)); $0.fillEllipse(in: CGRect(x: -6, y: -6, width: 12, height: 12)) } }
        probe?.requested()
        let target = pace == .full ? DrawClock.preferredPresentation(previous: l.timestamp, next: now) : nil
        overlay.presentation.submit(pic, renderer: overlay.renderer, layer: overlay.view.metal, probe: probe, target: target)

        if log {
            note("frames"); note("mode:\(brain.mode)")
            if now - lastLog > 2 {
                print("gpu \(String(format: "%.2f", overlay.renderer.gpuTime * 1000))ms pointerVisible=\(pointer.isVisible)", counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
                counts = [:]; lastLog = now
            }
        }
    }

    // MARK: menu

    private func makeMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Self.glyph(look)
        let m = NSMenu(); m.delegate = self; status.menu = m
    }
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func item(_ title: String, _ a: Selector?, on: Bool = false, tag: Int = 0, to menu: NSMenu? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: a, keyEquivalent: ""); i.target = self; i.state = on ? .on : .off; i.tag = tag
            (menu ?? m).addItem(i); return i
        }
        let p = item(paused ? "继续" : "暂停", #selector(togglePause)); p.keyEquivalent = "c"; p.keyEquivalentModifierMask = [.control, .option, .command]
        m.addItem(.separator())
        let looks = item("形象", nil); looks.submenu = NSMenu()
        for (i, l) in Look.allCases.enumerated() { _ = item(l.name, #selector(setLook), on: l == look, tag: i, to: looks.submenu) }
        let size = item("大小", nil); size.submenu = NSMenu()
        for (i, s) in Self.sizes.enumerated() { _ = item(s.0, #selector(setSize), on: abs(s.1 - Double(overlay.unit)) < 0.01, tag: i, to: size.submenu) }
        m.addItem(.separator())
        _ = item("登录时自动启动", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        _ = item("退出", #selector(NSApplication.terminate)).target = NSApp
    }

    @objc private func setLook(_ i: NSMenuItem) {
        prefs.set(Look.allCases[i.tag].rawValue, forKey: "look"); applySettings()
        status.button?.image = Self.glyph(look); wake()
    }
    @objc private func setSize(_ i: NSMenuItem) {
        let u = Self.sizes[i.tag].1; prefs.set(u, forKey: "unit")
        try? overlay.resize(unit: u); applySettings(); wake()
    }
    @objc private func toggleLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { let a = NSAlert(); a.messageText = "无法更改登录项"; a.informativeText = error.localizedDescription; NSApp.activate(ignoringOtherApps: true); a.runModal() }
    }

    /// Menu bar glyph: a round head with the ears of the chosen cat.
    private static func glyph(_ look: Look) -> NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            let b = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 2, width: 15, height: 12.5))
            for s in [-1.0, 1.0] where look != .tiantian {
                let e = NSBezierPath()
                for (n, p) in [(2.2, 13.6), (6.6, 17.2), (6.9, 9.5)].enumerated() { let q = NSPoint(x: 9 + p.0 * s, y: p.1); n == 0 ? e.move(to: q) : e.line(to: q) }
                e.close(); if s > 0 { b.append(e) } else { b.append(e.reversed) }
            }
            for s in [-1.0, 1.0] where look == .tiantian {
                let e = NSBezierPath(ovalIn: NSRect(x: -3.6, y: -2, width: 7.2, height: 4))
                e.transform(using: AffineTransform(rotationByRadians: -0.5 * s))
                e.transform(using: AffineTransform(translationByX: 9 + 5 * s, byY: 13)); b.append(e)
            }
            b.fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            for x in [4.6, 10.6] { NSBezierPath(ovalIn: NSRect(x: x, y: 6.6, width: 2.8, height: 3.4)).fill() }
            let n = NSBezierPath(); n.move(to: NSPoint(x: 7.7, y: 4)); n.line(to: NSPoint(x: 9, y: 5.4)); n.line(to: NSPoint(x: 10.3, y: 4)); n.lineWidth = 1; n.stroke()
            return true
        }
        i.isTemplate = true; return i
    }
}
