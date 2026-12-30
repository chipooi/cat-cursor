import WinHost

/// The cat on a Windows desk. `WinHost` runs the loop and calls `tick` once per screen refresh.
final class App {
    static let sizes: [(String, Float)] = [("小", 1.15), ("中", 1.5), ("大", 2.0), ("特大", 2.7)]
    static let shared = App()

    private var unit: Float = 1.5, look = Look.tiantian, paused = false
    private lazy var brain = Brain(unit: unit)
    private var input = DeskInput(), clock = DrawClock(), lead = Lead()
    private var renderer: Renderer?, scale: Float = 0
    /// The pointer in points with y up, as the cat knows it, and in pixels as Windows does.
    private var mouse = SIMD2<Double>.zero, at = SIMD2<Int32>.zero
    private var out = false, skip = false, frames = 0, lastTick = 0.0, lastMotion = 0.0
    private var counts: [String: Int] = [:], lastLog = 0.0

    // MARK: start

    /// False if this computer cannot show the cat.
    func start() -> Bool {
        if let s = load("look"), let l = Look(rawValue: s) { look = l }
        if let s = load("unit"), let u = Float(s), Self.sizes.contains(where: { $0.1 == u }) { unit = u }
        guard host_start() == 0 else { return false }
        let from = host_now()
        guard host_shaders(ShaderText.hlsl, wide(folder() + "shaders.bin")) == 0 else { return false }
        host_log("card \(String(cString: host_card())), shaders after \(host_now() - from) s")
        drawIcon()
        host_spawn_guard()
        host_listen(1)
        host_run({ App.shared.tick() }, { App.shared.fill($0!) }, { App.shared.command($0) })
        return true
    }

    private func folder() -> String {
        var path = [UInt16](repeating: 0, count: 300)
        guard host_folder(&path, 300) == 0 else { return "" }
        return String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
    }
    private func load(_ key: String) -> String? {
        var value = [UInt16](repeating: 0, count: 64)
        guard host_load(wide(key), &value, 64) == 0 else { return nil }
        return String(decoding: value.prefix { $0 != 0 }, as: UTF16.self)
    }

    // MARK: desk

    private func tick() -> Int32 {
        var d = HostDesk(); host_desk(&d)
        let moved = d.x != at.x || d.y != at.y
        if moved { lastMotion = d.now }
        if d.scale != scale { scale = d.scale; renderer = nil }
        mouse += SIMD2(Double(d.x - at.x), Double(at.y - d.y)) / Double(scale)
        at = SIMD2(d.x, d.y)
        let away = paused || d.away != 0
        guard !away, d.cursor > 0 else {
            // Another shape shows by itself. Where the cat cannot go, the arrow has to come back.
            if out { hide() }
            if away || d.cursor < 0 { host_arrow(1) }
            return Int32(away ? HostPaceStopped : d.now - lastMotion < 0.12 ? HostPaceFull : HostPaceSleeping)
        }
        if !out { appear(d) }

        for (bit, paw) in [(UInt32(1), Brain.Paw.left), (2, .right), (4, .both)] where d.pressed & bit != 0 { input.record(paw) }
        if d.wheel != 0 { input.wheel(d.wheel * 12) }
        if d.volume != 0 { input.volumeChanged() }
        let busy = moved || d.buttons != 0 || input.pending || d.cursor == HostCursorBusy
        input.sample(Int(d.buttons))
        let calm = busy || input.pending ? 0 : brain.calm
        if calm == 3, lastTick != 0, frames > 2 { return Int32(HostPaceStopped) }
        place(d)
        if frames >= 2 { host_arrow(0) }        // only once there is a dot to take its place
        let pace = calm >= 2 ? HostPaceSleeping : calm == 1 ? HostPaceSitting : HostPaceFull
        guard clock.due(d.now) else { return Int32(pace) }
        if host_drawn_by_processor() != 0, frames > 2, !input.pending { skip.toggle(); if skip { return Int32(pace) } }

        var s = input.consume()
        s.mouse = SIMD2(Float(mouse.x), Float(mouse.y))
        s.left = d.buttons & 1 != 0; s.right = d.buttons & 2 != 0; s.middle = d.buttons & 4 != 0
        s.loading = d.cursor == HostCursorBusy
        let dt = lastTick == 0 ? 1.0 / 60 : min(max(d.now - lastTick, 0.001), 0.1); lastTick = d.now
        var pic = brain.step(Float(dt), s); pic.look = look
        show(pic, d)
        if host_logging() != 0 { note(d) }
        return Int32(pace)
    }

    /// Starts afresh: never replays a click, drag or speed from the program that had the pointer.
    private func appear(_ d: HostDesk) {
        brain = Brain(unit: unit)
        input.reset(enabled: true, buttons: Int(d.buttons))
        clock = DrawClock(); lead = Lead(); lastTick = 0; frames = 0; out = true
        place(d)
    }
    private func hide() {
        host_show(0); out = false
        input.reset(enabled: false, buttons: 0)
        host_log("cat away")
    }

    private func place(_ d: HostDesk) {
        let q = (lead.forecast(mouse, d.now) - mouse) * Double(scale)
        let x = min(max(d.x + Int32(q.x.rounded()), d.left), d.right - 1), y = min(max(d.y - Int32(q.y.rounded()), d.top), d.bottom - 1)
        let half = Int32(side) / 2
        host_place(x - half, y - half)
    }
    private var side: Int { Int((Frame.span * unit * scale).rounded()) }

    private func show(_ pic: Picture, _ d: HostDesk) {
        if renderer == nil { renderer = Renderer(size: side, perUnit: unit * scale) }
        if let r = renderer, r.draw(pic), host_present() == 0 {
            frames += 1
            if frames == 1 { host_show(1); place(d); host_log("cat out, \(side) px") }
            return
        }
        // the graphics card was reset, updated or unplugged
        host_arrow(1); hide(); renderer = nil
        if host_reset() != 0 { failure(); host_quit() }
    }

    private func note(_ d: HostDesk) {
        counts["frames", default: 0] += 1; counts["\(brain.mode)", default: 0] += 1
        guard d.now - lastLog > 1 else { return }
        host_log("at \(d.x),\(d.y) cursor \(d.cursor) " + counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        counts = [:]; lastLog = d.now
    }

    func failure() {
        host_alert(wide("猫咪光标无法启动"), wide("需要支持 Direct3D 11 的 Windows 10 或更新的系统。\n\n" + String(cString: host_error())))
    }

    // MARK: tray

    private func fill(_ menu: UnsafeMutableRawPointer) {
        host_menu_item(menu, wide((paused ? "继续" : "暂停") + "\tCtrl+Alt+Shift+C"), 1, 0)
        host_menu_line(menu)
        let looks = host_menu_sub(menu, wide("形象"))
        for (i, l) in Look.allCases.enumerated() { host_menu_item(looks, wide(l.name), Int32(10 + i), l == look ? 1 : 0) }
        let sizes = host_menu_sub(menu, wide("大小"))
        for (i, s) in Self.sizes.enumerated() { host_menu_item(sizes, wide(s.0), Int32(20 + i), s.1 == unit ? 1 : 0) }
        host_menu_line(menu)
        host_menu_item(menu, wide("登录时自动启动"), 2, host_autostart())
        host_menu_item(menu, wide("退出"), 3, 0)
    }

    private func command(_ id: Int32) {
        switch id {
        case 1:
            paused.toggle()
            host_listen(paused ? 0 : 1)
            host_log(paused ? "paused" : "resumed")
        case 2:
            if host_set_autostart(host_autostart() == 0 ? 1 : 0) != 0 { host_alert(wide("无法更改启动项"), wide("Windows 没有接受这个改动。")) }
        case 3: host_quit()
        case 10..<20 where Int(id) - 10 < Look.allCases.count:
            look = Look.allCases[Int(id) - 10]
            host_store(wide("look"), wide(look.rawValue)); drawIcon()
        case 20..<30 where Int(id) - 20 < Self.sizes.count:
            unit = Self.sizes[Int(id) - 20].1
            host_store(wide("unit"), wide("\(unit)")); renderer = nil; out = false
        default: break
        }
    }

    private func drawIcon() {
        let side = Int(host_tray_side())
        renderer = nil                          // the window's own is made again for the next frame
        if let face = Self.face(look, side) { host_tray(face, Int32(side), wide("猫咪光标 · \(look.name)")) }
    }

    /// A cat's face for the tray, drawn four times too large and averaged down.
    static func face(_ look: Look, _ small: Int) -> [UInt8]? {
        let big = small * 4
        var p = Picture(); p.look = look; p.pose = Act.stand(0.2); p.yaw = -0.35; p.shadow.strength = 0
        let h = Rig.head(p.pose)
        p.offset = -Camera.project(SIMD3(sin(p.yaw) * h.z + cos(p.yaw) * h.x, h.y, cos(p.yaw) * h.z - sin(p.yaw) * h.x)) - SIMD2(0, 1.5)
        guard let r = Renderer(size: big, perUnit: Float(big) / 46), r.draw(p), let from = r.pixels() else { return nil }
        var to = [UInt8](repeating: 0, count: small * small * 4)
        for y in 0..<small { for x in 0..<small { for k in 0..<4 {
            var sum = 0
            for j in 0..<4 { for i in 0..<4 { sum += Int(from[((y * 4 + j) * big + x * 4 + i) * 4 + k]) } }
            to[(y * small + x) * 4 + k] = UInt8(sum / 16)
        } } }
        return to
    }
}
