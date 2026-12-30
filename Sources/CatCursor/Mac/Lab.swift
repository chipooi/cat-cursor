import AppKit
import Metal

extension Lab {
    /// `LAB_LOOK=black` draws another cat.
    static let look = ProcessInfo.processInfo.environment["LAB_LOOK"].flatMap(Look.init) ?? .tiantian

    static func save(_ image: CGImage, _ path: String) {
        let rep = NSBitmapImageRep(cgImage: image)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    static func grid(_ cells: [(String, CGImage)], columns: Int, side: Int, path: String, label: CGFloat = 12) {
        let rows = (cells.count + columns - 1) / columns
        let c = CGContext(data: nil, width: columns * side, height: rows * side, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        for (i, cell) in cells.enumerated() {
            let x = i % columns * side, y = (rows - 1 - i / columns) * side
            c.draw(cell.1, in: CGRect(x: x, y: y, width: side, height: side))
            if ProcessInfo.processInfo.environment["LAB_PLAIN"] != nil { continue }
            (cell.0 as NSString).draw(at: NSPoint(x: x + Int(label / 2), y: y + 4),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: label), .foregroundColor: NSColor.darkGray])
        }
        save(c.makeImage()!, path)
    }

    static func turnaround(_ path: String) throws {
        let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, points: 380, scale: 1, unit: 5.2)
        let views: [(String, Float)] = [("front-left", -0.75), ("left", -.pi / 2), ("front", 0), ("back", .pi), ("back-right", 2.4), ("right", .pi / 2)]
        var cells = views.map { v -> (String, CGImage) in
            var p = Picture(); p.look = look; p.pose = Act.stand(0.2); p.yaw = v.1; p.offset = SIMD2(0, -20); return (v.0, r.image(p))
        }
        for (n, pose, yaw) in [("sit", Act.sit(1.8), Float(-0.6)), ("loaf", Act.loaf(2.4), -0.6), ("sleep", Act.sleep(3), -0.6)] {
            var p = Picture(); p.look = look; p.pose = pose; p.yaw = yaw; p.offset = SIMD2(0, -20); cells.append((n, r.image(p)))
        }
        grid(cells, columns: 3, side: 380, path: path)
        print("gpu ms", r.gpuTime * 1000)
    }
}

extension Lab {
    static func actions(_ dir: String, only: String?) throws {
        let unit = ProcessInfo.processInfo.environment["LAB_UNIT"].flatMap(Float.init) ?? 1.5, side = Int(unit * 180)
        let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, points: CGFloat(side), scale: 1, unit: CGFloat(unit))
        for clip in clips where only == nil || clip.name.contains(only!) {
            var cells: [(String, CGImage)] = []
            let total = Int(clip.length * 60), every = max(1, total / clip.shots)
            play(clip, fps: 60, unit: unit, look: look) { i, t, p in
                if i % every == every - 1, cells.count < clip.shots { cells.append((String(format: "%@ %.2f", clip.name, t), r.image(p))) }
            }
            grid(cells, columns: 8, side: side, path: "\(dir)/\(clip.name.replacingOccurrences(of: " ", with: "-")).png")
        }
    }
}

extension Lab {
    static func icon(_ path: String) throws {
        let side = 1024
        let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, points: CGFloat(side), scale: 1, unit: 11.4)
        var p = Picture(); p.pose = Act.stand(0.2); p.yaw = -0.55; p.offset = SIMD2(-1, -25)
        p.pose.tailSide = -0.5; p.pose.tailLift = 0.75
        let cat = r.image(p, paper: .zero)
        let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let box = CGRect(x: 100, y: 100, width: 824, height: 824)
        c.addPath(CGPath(roundedRect: box, cornerWidth: 185, cornerHeight: 185, transform: nil)); c.clip()
        let g = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 0.58, green: 0.83, blue: 0.77, alpha: 1), CGColor(srgbRed: 0.33, green: 0.62, blue: 0.57, alpha: 1)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
        c.draw(cat, in: CGRect(x: 0, y: 0, width: side, height: side))
        save(c.makeImage()!, path)
    }
}

extension Lab {
    /// Ideal display timings for the whole idle cycle, including the deep sleep cutoff.
    static func idle() {
        let b = Brain(unit: 1.5)
        var s = Senses(), clock = DrawClock(), last = 0.0, time = 0.0
        var drawn = [Int](repeating: 0, count: 105)
        while time < Double(drawn.count) {
            let calm = time <= 1 ? 0 : b.calm
            if calm == 3 { break }
            s.mouse.x = Float(min(time, 1) * 300)
            if clock.due(time) {
                _ = b.step(time == 0 ? 1/60 : Float(time - last), s)
                last = time
                drawn[Int(time)] += 1
            }
            time += 1.0 / (calm == 2 ? 15 : calm == 1 ? 30 : 120)
        }
        print("frames per second at rest:", drawn)
    }
}

extension Lab {
    static func bench() throws {
        for unit in [1.15, 1.5, 2.0, 2.7] as [CGFloat] {
            let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, points: Overlay.span * unit, scale: 2, unit: unit)
            var total = 0.0
            for i in 0..<30 { var p = Picture(); p.look = look; p.pose = Act.move(Float(i) / 30, Gait(gallop: 1), 0); p.yaw = Float(i) * 0.2; _ = r.image(p); total += r.gpuTime }
            print("size \(unit): \(r.size) px, gpu \(String(format: "%.2f", total / 30 * 1000)) ms/frame")
        }
    }

    /// All the cats side by side: standing, chasing, sitting.
    static func looks(_ path: String) throws {
        let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, points: 260, scale: 2, unit: 2.9)
        var cells: [(String, CGImage)] = []
        for (pose, yaw) in [(Act.stand(0.2), Float(-0.75)), (Act.move(0.42, Gait(gallop: 1), 0), 1.05), (Act.sit(3), -0.6)] {
            for l in Look.allCases {
                var p = Picture(); p.look = l; p.pose = pose; p.yaw = yaw; p.offset = SIMD2(yaw < 0 ? -5 : 5, -21)
                cells.append((yaw == -0.75 ? l.name : "", r.image(p)))
            }
        }
        grid(cells, columns: 3, side: 520, path: path, label: 30)
    }

    /// One labelled picture of everything the cat does.
    static func overview(_ path: String) throws {
        let unit: Float = 1.5
        let r = try Renderer(device: MTLCreateSystemDefaultDevice()!, points: 400, scale: 2, unit: CGFloat(unit))
        let wanted: [(String, String, Float)] = [("慢移", "stalk left", 1.18), ("移动", "walk left", 0.6), ("快速移动", "run right", 0.42), ("左键", "left click", 0.26), ("右键", "right click", 0.26), ("中键", "middle click", 0.26), ("拖拽", "drag", 0.9), ("滚轮", "scroll", 0.55),
                                                 ("调音量", "volume", 0.5), ("轻晃", "shake gently", 1.6), ("猛晃", "shake hard", 2.3), ("打开 App", "loading", 1.0), ("坐", "rest", 5.8), ("伸爪试探", "rest", 10.3), ("趴", "rest", 24), ("睡觉", "rest", 44)]
        var cells: [(String, CGImage)] = []
        for (label, name, at) in wanted {
            var shot: Picture?
            play(clips.first { $0.name == name }!, fps: 60, unit: unit, look: look) { _, t, p in if shot == nil, t >= at { shot = p } }
            // the cat sits in the upper middle of its window; trim the empty rest
            let x = shot!.offset.x, dot = x < -45 ? 350 : x < 0 ? 276 : 144
            cells.append((label, r.image(shot!).cropping(to: CGRect(x: 400 - dot, y: 166, width: 420, height: 420))!))
        }
        grid(cells, columns: 8, side: 420, path: path, label: 26)
    }
}
