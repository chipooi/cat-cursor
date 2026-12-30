import AppKit

/// Measures the real window and display link while a script moves the mouse.
///   CatCursor --live walk|slow|run|drag|stand|sit|sleep|stopped [seconds] [builtin|external] [unit]
final class Probe {
    let scenario: String, seconds: Double, unit: CGFloat
    var ticks = 0, frames = 0
    private(set) var finished = false
    private var measuringFrom = Double.infinity
    private var didPress = false
    private var requests = [Double](), moves = [Double](), toWindow = [Double]()

    // Main thread only. The window call and the drawable presentation are independent.
    func moved(tick: Double, entered: Double) {
        let end = CACurrentMediaTime()
        moves.append((end - entered) * 1000)
        toWindow.append((end - tick) * 1000)
    }

    func requested() {
        frames += 1
        requests.append(CACurrentMediaTime())
    }

    private var commits = 0, skips = 0, errors = 0, discarded = 0
    private let screen: NSScreen?
    private var start: CFTimeInterval?, centre = NSPoint.zero
    private let lock = NSLock()
    private var shown: [CFTimeInterval] = [], age: [CFTimeInterval] = []

    init(_ args: [String]) {
        scenario = args[0]
        seconds = args.count > 1 ? Double(args[1]) ?? 0 : 5
        unit = args.count > 3 ? CGFloat(Double(args[3]) ?? 0) : 1.5
        func builtin(_ s: NSScreen) -> Bool { CGDisplayIsBuiltin(s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID) != 0 }
        let want = args.count > 2 ? args[2] : ""
        screen = want == "" ? NSScreen.main : NSScreen.screens.first { builtin($0) == (want == "builtin") }
        guard let screen, ["", "builtin", "external"].contains(want),
              ["walk", "slow", "run", "drag", "stand", "sit", "sleep", "stopped", "follow"].contains(scenario),
              seconds.isFinite, seconds > 0, (0.5...4.0).contains(unit) else {
            fputs("Invalid scenario, duration, display or size.\n", stderr)
            exit(2)
        }
        let f = screen.visibleFrame
        centre = NSPoint(x: f.maxX - 420, y: f.minY + 260)
    }
    /// How long to let the cat settle before measuring.
    private var warmUp: Double { ["sit": 2, "sleep": 3.5, "stopped": 64][scenario] ?? 1.2 }

    func mouse(_ now: CFTimeInterval) -> NSPoint {
        if start == nil, now > 0 { start = now }
        let t = now - (start ?? now)
        switch scenario {
        case "slow": return NSPoint(x: centre.x + 130 * cos(t * 0.4), y: centre.y + 100 * sin(t * 0.4))
        case "walk", "drag": return NSPoint(x: centre.x + 130 * cos(t * 1.9), y: centre.y + 100 * sin(t * 1.9))
        case "run": return NSPoint(x: centre.x + 260 * cos(t * 5.2), y: centre.y + 130 * sin(t * 5.2))
        case "follow": return NSEvent.mouseLocation
        default: return centre
        }
    }
    func applyButtons(to senses: inout Senses) {
        guard scenario == "drag" else { return }
        senses.left = true
        if !didPress { senses.pressed = [.left]; didPress = true }
    }

    func submitted(_ at: Double) { lock.withLock { if at >= measuringFrom { commits += 1 } } }
    func skipped(_ at: Double) { lock.withLock { if at >= measuringFrom { skips += 1 } } }
    func failed(_ at: Double) { lock.withLock { if at >= measuringFrom { errors += 1 } } }

    /// A frame decided at `at` reached the glass at `time`.
    func presented(_ time: CFTimeInterval, decided at: CFTimeInterval) {
        lock.withLock {
            guard at >= measuringFrom else { return }
            guard time > 0 else { discarded += 1; return }
            shown.append(time); age.append(time - at)
        }
    }

    private static func cpu() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    private static func power() -> (wakes: UInt64, energy: UInt64, memory: UInt64, instructions: UInt64, cycles: UInt64) {
        var i = rusage_info_v6()
        withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) } }
        return (i.ri_pkg_idle_wkups + i.ri_interrupt_wkups, i.ri_energy_nj, i.ri_phys_footprint, i.ri_instructions, i.ri_cycles)
    }

    func begin(renderer: @escaping () -> Renderer) {
        DispatchQueue.main.asyncAfter(deadline: .now() + warmUp) { [self] in
            let c = Self.cpu(), p = Self.power(), g = renderer().gpuTotal, t = CACurrentMediaTime(); ticks = 0; frames = 0
            requests.removeAll(keepingCapacity:true); moves.removeAll(keepingCapacity:true); toWindow.removeAll(keepingCapacity:true)
            lock.withLock {
                measuringFrom = t
                shown = []; age = []
                commits = 0; skips = 0; errors = 0; discarded = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
                finished = true
                let dt = CACurrentMediaTime() - t, q = Self.power()
                print(String(format: "%-7@ %3d Hz  cpu %5.2f%%  gpu %5.2f%%  ticks %5.1f/s  frames %5.1f/s  wakeups %5.1f/s  %5.1f mW  %5.1f MB", scenario as NSString, screen?.maximumFramesPerSecond ?? 0,
                             (Self.cpu() - c) / dt * 100, (renderer().gpuTotal - g) / dt * 100, Double(ticks) / dt, Double(frames) / dt,
                             Double(q.wakes - p.wakes) / dt, Double(q.energy - p.energy) / dt / 1e6, Double(q.memory) / 1_048_576), terminator: "")
                // Include only frames requested inside the sample. Allow the presentation
                // callbacks to drain without adding that wait to CPU or power measurements.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
                    report()
                    if frames > 0, q.instructions > p.instructions, q.cycles > p.cycles {
                        print(String(format: "  %.0f instructions/frame  %.0f cycles/frame", Double(q.instructions - p.instructions) / Double(frames), Double(q.cycles - p.cycles) / Double(frames)), terminator: "")
                    }
                    print("")
                    exit(0)
                }
            }
        }
    }

    private func report() {
        lock.lock()
        defer { lock.unlock() }
        if shown.count > 10 {
            let s = shown.sorted(), gaps = zip(s.dropFirst(), s).map { ($0 - $1) * 1000 }, usual = gaps.sorted()[gaps.count / 2]
            print(String(format: "  | on glass: every %.1f ms, uneven %d of %d, longest %.1f ms, %.1f ms after deciding", usual, gaps.filter { abs($0 - usual) > usual * 0.4 }.count, gaps.count, gaps.max()!, age.reduce(0, +) / Double(age.count) * 1000), terminator: "")
        }
        let p95 = age.isEmpty ? 0 : age.sorted()[Int(Double(age.count - 1) * 0.95)] * 1000
        print(String(format: "  | attempts %d submitted %d presented %d skipped %d errors %d discarded %d p95 %.2f ms", frames, commits, shown.count, skips, errors, discarded, p95), terminator: "")
        if !moves.isEmpty {
            let index = Int(Double(moves.count - 1) * 0.95)
            let gaps = zip(requests.dropFirst(), requests).map { ($0 - $1) * 1000 }
            let typical = gaps.isEmpty ? 0 : gaps.sorted()[gaps.count / 2]
            let uneven = gaps.filter { abs($0 - typical) > typical * 0.4 }.count
            print(String(format: "  | move95 %.3f ms tickToWindow95 %.3f ms requestUneven %d/%d",
                         moves.sorted()[index], toWindow.sorted()[index], uneven, gaps.count), terminator: "")
        }
    }
}
