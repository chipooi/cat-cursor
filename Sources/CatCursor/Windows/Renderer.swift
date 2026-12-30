import WinHost

/// Swift text as Windows wants it.
func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

/// Hands pictures to the graphics card. There is one of these at a time: it sizes what `WinHost` draws into.
struct Renderer {
    let size: Int, perUnit: Float

    /// `size` is the side of the square window in pixels, `perUnit` its pixels per cat unit.
    init?(size: Int, perUnit: Float) {
        self.size = size; self.perUnit = perUnit
        guard host_resize(Int32(size), Int32(Frame.tile(size: size, perUnit: perUnit))) == 0 else { return nil }
    }

    func draw(_ pic: Picture, paper: SIMD4<Float> = .zero) -> Bool {
        let f = Frame(pic, size: size, perUnit: perUnit, paper: paper)
        var drawn = false
        if let side = f.slate, host_slate_begin(Int32(side)) == 0 {
            let c = CGContext(side: side, scale: perUnit), o = -f.shift / perUnit
            c.translateBy(x: Double(o.x), y: Double(o.y))
            if let angle = pic.yarnAngle { Effects.yarn(c, angle) } else { pic.extras?(c) }
            host_slate_end()
            drawn = true
        }
        let a = f.scene.area
        return withUnsafeBytes(of: f.scene) { s in
            withUnsafeBytes(of: f.deco) { d in
                host_render(s.baseAddress, Int32(s.count), d.baseAddress, Int32(d.count), Int32(max(1, a.z - a.x)), Int32(max(1, a.w - a.y)), drawn ? 1 : 0) == 0
            }
        }
    }

    /// The last picture, four bytes a pixel.
    func pixels() -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: size * size * 4)
        return host_read_back(&out) == 0 ? out : nil
    }
}
