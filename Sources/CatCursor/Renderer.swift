import AppKit
import Metal
import QuartzCore
import simd

/// CoreGraphics effects tile in shared storage. Integer tile origins preserve pixel alignment.
final class Slate {
    let context: CGContext, texture: MTLTexture, size: Int
    private let buffer: MTLBuffer
    private var yarnAngle: Float?

    init(device: MTLDevice, size: Int, scale: CGFloat) {
        self.size = size
        let align = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
        let row = (size * 4 + align - 1) / align * align
        buffer = device.makeBuffer(length: row * size, options: .storageModeShared)!
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        texture = buffer.makeTexture(descriptor: d, offset: 0, bytesPerRow: row)!
        context = CGContext(data: buffer.contents(), width: size, height: size, bitsPerComponent: 8, bytesPerRow: row,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)   // origin = the dot
        context.scaleBy(x: scale, y: scale)
    }

    func draw(offset: SIMD2<Float> = .zero, _ body: (CGContext) -> Void) {
        yarnAngle = nil
        memset(buffer.contents(), 0, buffer.length)
        context.saveGState()
        context.translateBy(x: CGFloat(offset.x), y: CGFloat(offset.y))
        body(context)
        context.restoreGState()
    }

    func drawYarn(_ angle: Float, base: inout Data?) {
        if angle == yarnAngle { return }
        if let saved = base {
            _ = saved.withUnsafeBytes { bytes in
                memcpy(buffer.contents(), bytes.baseAddress!, buffer.length)
            }
        } else {
            draw { Effects.yarnBase($0) }
            base = Data(bytes: buffer.contents(), count: buffer.length)
        }
        context.saveGState()
        Effects.wind(context, angle)
        context.restoreGState()
        yarnAngle = angle
    }
}

/// One finished picture: where the cat is and what floats around it.
/// Positions are in cat units from the hot spot, y up.
struct Picture {
    var look = Look.tiantian
    var pose = Pose()
    var yaw: Float = -0.9
    var trail = Trail()
    var offset = SIMD2<Float>(0, 0)
    var alpha: Float = 1
    var shadow = Shadow()
    var dust: [SIMD4<Float>] = []        // centre, radius, alpha; at most six
    var dot = Dot()
    /// Rarer things (bubble, hearts, yarn …) are drawn with CoreGraphics, only while present.
    enum EffectRegion { case full, centre, sleep(SIMD2<Float>) }
    var effectRegion: EffectRegion = .full
    var yarnAngle: Float?
    var extras: ((CGContext) -> Void)?

    struct Shadow { var length: Float = 21, width: Float = 15, strength: Float = 1 }
    struct Dot { var style: DotStyle = .hidden; var squash: Float = 0; var covered = false }
}

/// Mirrors `Deco` in the shader.
private struct Deco {
    var view = SIMD4<Float>(), paper = SIMD4<Float>(), shadow = SIMD4<Float>(), shadowSize = SIMD4<Float>(), dot = SIMD4<Float>()
    var dust: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero)
    var box = SIMD4<Float>(), effects = SIMD4<Float>()
}

final class Renderer {
    let device: MTLDevice, queue: MTLCommandQueue
    /// Drawable pixels, pixels per cat unit.
    let size: Int, perUnit: Float
    private let ss = 2
    private let trace: MTLComputePipelineState, ink: MTLComputePipelineState, blend: MTLComputePipelineState
    private let colour: MTLTexture, depth: MTLTexture, inked: MTLTexture
    /// Side of the square the cat is traced into, in trace pixels.
    private let tile: Int
    private let slateScale: CGFloat
    // Encoding is serial. A GPU completion can arrive on another thread.
    private let lock = NSLock()
    private var free = [0, 1, 2]
    private var slates = [Slate?](repeating: nil, count: 3)
    private var yarnBase: Data?
    private var lastScene: Scene?
    private(set) var reused = 0
    private var lastSucceeded = false
    private var lastGPU = 0.0, totalGPU = 0.0
    var gpuTime: Double { lock.withLock { lastGPU } }
    var gpuTotal: Double { lock.withLock { totalGPU } }

    /// `points` is the side of the square view, `scale` its backing scale, `unit` points per cat unit.
    init(device: MTLDevice, points: CGFloat, scale: CGFloat, unit: CGFloat) throws {
        self.device = device
        queue = device.makeCommandQueue(maxCommandBufferCount: 4)!
        size = Int((points * scale).rounded()); perUnit = Float(unit * scale)
        let kernels = try Self.pipelines(device)
        trace = kernels.trace; ink = kernels.ink; blend = kernels.blend
        tile = min(size * ss, Int((104 * perUnit * Float(ss)).rounded(.up)))
        slateScale = unit * scale
        let side = tile
        func tex(_ f: MTLPixelFormat) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: side, height: side, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
            return device.makeTexture(descriptor: d)!
        }
        colour = tex(.rgba8Unorm); depth = tex(.rg16Float); inked = tex(.rgba8Unorm)
    }

    private struct Kernels {
        let trace, ink, blend: MTLComputePipelineState
    }
    private static let pipelineLock = NSLock()
    private static var cached: Kernels?
    private static func pipelines(_ device: MTLDevice) throws -> Kernels {
        try pipelineLock.withLock {
            if let cached, cached.trace.device.registryID == device.registryID { return cached }
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            func kernel(_ name: String) throws -> MTLComputePipelineState {
                try device.makeComputePipelineState(function: lib.makeFunction(name: name)!)
            }
            let result = try Kernels(trace: kernel("trace"), ink: kernel("ink"), blend: kernel("blend"))
            cached = result
            return result
        }
    }

    private func effects(_ pic: Picture, slot: Int, deco: inout Deco) -> Slate? {
        guard pic.yarnAngle != nil || pic.extras != nil else { return nil }
        let centre: SIMD2<Float>, radius: Float
        switch pic.effectRegion {
        // Keep the native raster origin on very small 1× targets. At this scale
        // rebasing CoreGraphics paths can alter the antialiasing of fine threads.
        case .centre: centre = .zero; radius = perUnit < 1.5 ? Float(size) : 22
        case .sleep(let location): centre = location; radius = 32
        case .full: centre = .zero; radius = Float(size)
        }
        let side = min(size, 2 * Int(ceil(radius * perUnit)) + size % 2)
        let half = Float(size - side) / 2
        let delta = simd_clamp((centre * perUnit).rounded(.toNearestOrAwayFromZero), SIMD2(repeating: -half), SIMD2(repeating: half))
        let x = half + delta.x, y = half - delta.y
        deco.effects = SIMD4(x, y, x + Float(side), y + Float(side))
        deco.view.w = 1
        if slates[slot]?.size != side {
            slates[slot] = Slate(device: device, size: side, scale: slateScale)
        }
        let slate = slates[slot]!
        if let angle = pic.yarnAngle { slate.drawYarn(angle, base: &yarnBase) }
        else if let extras = pic.extras { slate.draw(offset: -delta / perUnit, extras) }
        return slate
    }

    @discardableResult
    func draw(_ pic: Picture, into target: MTLTexture, paper: SIMD4<Float> = .zero,
              present: CAMetalDrawable? = nil, at targetTime: CFTimeInterval? = nil, wait: Bool = false,
              failed: (() -> Void)? = nil) -> Bool {
        let (availableSlot, ready) = lock.withLock { () -> (Int?, Bool) in
            let ready = free.count == 3 && lastSucceeded
            return (free.popLast(), ready)
        }
        guard let slot = availableSlot else { return false }
        guard let cmd = queue.makeCommandBuffer(), let c = cmd.makeComputeCommandEncoder() else {
            lock.withLock { free.append(slot) }
            return false
        }
        let k = perUnit * Float(ss), mid = Float(size * ss) / 2, full = Float(size * ss)
        // keep lines readable when the cat is small
        var (s, low, high) = Rig.scene(pic.pose, yaw: pic.yaw, trail: pic.trail, look: pic.look, least: SIMD2(1.3, 2.6) / perUnit)
        s.view = SIMD4(k, mid + pic.offset.x * k, mid - pic.offset.y * k, Float(ss))
        s.edge.w = pic.alpha
        // only the box around the cat is traced
        func snap(_ v: Float) -> Float { min(max((v / Float(ss)).rounded(.down) * Float(ss), 0), full) }
        let x0 = snap(s.view.y + low.x * k), y0 = snap(s.view.z - high.y * k)
        s.area = SIMD4(x0, y0, min(snap(s.view.y + high.x * k) + Float(ss), full, x0 + Float(tile)), min(snap(s.view.z - low.y * k) + Float(ss), full, y0 + Float(tile)))

        var d = Deco()
        d.view = SIMD4(perUnit, Float(size) / 2, Float(size) / 2, 0); d.paper = paper
        d.shadow = SIMD4(pic.offset.x + 3, pic.offset.y - 0.5, cos(pic.yaw - .pi / 2), sin(pic.yaw - .pi / 2))
        d.shadowSize = SIMD4(pic.shadow.length, pic.shadow.width, pic.shadow.strength, Camera.sinP)
        let q = pic.dot.squash
        d.dot = SIMD4(pic.dot.style == .dot ? 1 : pic.dot.style == .beam ? 2 : 0, 1 + 0.45 * q, 1 - 0.5 * q, pic.dot.covered ? 1 : 0)
        withUnsafeMutableBytes(of: &d.dust) { raw in
            let to = raw.bindMemory(to: SIMD4<Float>.self)
            for (i, v) in pic.dust.suffix(6).enumerated() { to[i] = v }
        }
        let slate = effects(pic, slot: slot, deco: &d)

        // cat, shadow, dust and dot; the rest of the window stays clear
        var lo = simd_min(simd_min(low + pic.offset, pic.offset - 25), SIMD2(-12, -12)), hi = simd_max(simd_max(high + pic.offset, pic.offset + 28), SIMD2(12, 12))
        for v in pic.dust { lo = simd_min(lo, SIMD2(v.x, v.y) - v.z - 1); hi = simd_max(hi, SIMD2(v.x, v.y) + v.z + 1) }
        d.box = SIMD4(lo.x, -hi.y, hi.x, -lo.y) * perUnit + Float(size) / 2

        if slate != nil {
            d.box.x = min(d.box.x, d.effects.x); d.box.y = min(d.box.y, d.effects.y)
            d.box.z = max(d.box.z, d.effects.z); d.box.w = max(d.box.w, d.effects.w)
        }
        // When only the decorations change, reuse the last finished native-resolution
        // image. The shader inputs are packed SIMD4s. Never round or quantise a pose.
        let identical = ready && lastScene.map { previous in
            withUnsafeBytes(of: previous) { a in
                withUnsafeBytes(of: s) { b in a.elementsEqual(b) }
            }
        } == true
        c.setBytes(&s, length: MemoryLayout<Scene>.stride, index: 0)
        if identical {
            reused += 1
        } else {
            lastScene = s
            let grid = MTLSize(width: max(1, Int(s.area.z - s.area.x)), height: max(1, Int(s.area.w - s.area.y)), depth: 1)
            let group = MTLSize(width: 8, height: 8, depth: 1)
            c.setComputePipelineState(trace)
            c.setTexture(colour, index: 0); c.setTexture(depth, index: 1)
            c.dispatchThreads(grid, threadsPerThreadgroup: group)
            c.setComputePipelineState(ink)
            c.setTexture(inked, index: 2)
            c.dispatchThreads(grid, threadsPerThreadgroup: group)
        }
        c.setComputePipelineState(blend)
        c.setBytes(&d, length: MemoryLayout<Deco>.stride, index: 1)
        c.setTexture(inked, index: 0); c.setTexture(slate?.texture ?? inked, index: 1); c.setTexture(target, index: 2)
        c.dispatchThreads(MTLSize(width: size, height: size, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        c.endEncoding()
        cmd.addCompletedHandler { [self] b in
            lock.withLock {
                lastGPU = max(0, b.gpuEndTime - b.gpuStartTime)
                totalGPU += lastGPU
                lastSucceeded = b.status == .completed
                free.append(slot)
            }
            if b.status == .error { failed?() }
        }
        if let present {
            if let targetTime, targetTime > CACurrentMediaTime() { cmd.present(present, atTime: targetTime) }
            else { cmd.present(present) }
        }
        cmd.commit()
        if wait { cmd.waitUntilCompleted() }
        return true
    }

    func image(_ pic: Picture, paper: SIMD4<Float> = SIMD4(0.9, 0.9, 0.9, 1)) -> CGImage {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        d.usage = [.shaderWrite, .shaderRead]; d.storageMode = .shared
        let t = device.makeTexture(descriptor: d)!
        precondition(draw(pic, into: t, paper: paper, wait: true), "Unable to encode offline frame")
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        t.getBytes(ctx.data!, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        return ctx.makeImage()!
    }
}
