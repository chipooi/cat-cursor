import WinHost

extension Lab {
    /// Sheets of every movement, laid out like the Mac's so that the two can be laid on top of each other.
    static func actions(_ folder: String, _ look: Look) -> Bool {
        let unit: Float = 1.5, side = Int(unit * 180)
        guard let r = Renderer(size: side, perUnit: unit) else { return false }
        for clip in clips {
            var cells: [[UInt8]] = [], fine = true
            let total = Int(clip.length * 60), every = max(1, total / clip.shots)
            play(clip, fps: 60, unit: unit, look: look) { i, _, p in
                guard fine, i % every == every - 1, cells.count < clip.shots else { return }
                if r.draw(p, paper: SIMD4(0.9, 0.9, 0.9, 1)), let shot = r.pixels() { cells.append(shot) } else { fine = false }
            }
            guard fine else { return false }
            let wide8 = 8 * side, rows = (cells.count + 7) / 8
            var sheet = [UInt8](repeating: 0, count: wide8 * rows * side * 4)
            for (n, cell) in cells.enumerated() {
                let x = n % 8 * side, y = n / 8 * side
                for j in 0..<side { sheet.replaceSubrange(((y + j) * wide8 + x) * 4 ..< ((y + j) * wide8 + x + side) * 4, with: cell[j * side * 4 ..< (j + 1) * side * 4]) }
            }
            let name = String(clip.name.map { $0 == " " ? "-" : $0 })
            guard host_save_png(wide("\(folder)\\\(name).png"), sheet, Int32(wide8), Int32(rows * side)) == 0 else { return false }
        }
        return true
    }

    /// The tray icons at the usual sizes, one cat below the other.
    static func faces(_ folder: String) -> Bool {
        for side in [16, 24, 32] {
            var all: [UInt8] = []
            for look in Look.allCases { guard let f = App.face(look, side) else { return false }; all += f }
            guard host_save_png(wide("\(folder)\\tray-\(side).png"), all, Int32(side), Int32(side * Look.allCases.count)) == 0 else { return false }
        }
        return true
    }

    /// Milliseconds per picture at every size.
    static func bench() -> String {
        var out = "\(String(cString: host_card()))\n"
        for (_, unit) in App.sizes {
            for scale in [Float(1), 1.5, 2] {
                guard let r = Renderer(size: Int((Frame.span * unit * scale).rounded()), perUnit: unit * scale) else { continue }
                var from = 0.0
                for i in 0..<34 {
                    if i == 4 { host_finish(); from = host_now() }
                    var p = Picture(); p.pose = Act.move(Float(i) / 30, Gait(gallop: 1), 0); p.yaw = Float(i) * 0.2; _ = r.draw(p)
                }
                host_finish()
                out += "size \(unit) at \(Int(scale * 100))%: \(r.size) px, \((host_now() - from) / 30 * 1000) ms\n"
            }
        }
        return out
    }
}
