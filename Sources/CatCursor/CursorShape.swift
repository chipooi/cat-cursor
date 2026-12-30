import AppKit

/// Only the standard arrow can be replaced. A missing cursor is also a reason to
/// let the system handle it (for example when another app hides its cursor).
enum CursorShape {
    // A copy badge and the forbidden cursor can share the arrow's hotspot and extent.
    // Compare silhouettes, ignoring tint, on cursor changes only.
    private static let side = 32
    private static let arrow = silhouette(NSCursor.arrow.image)

    static func isArrow(_ cursor: NSCursor?) -> Bool {
        guard let cursor else { return false }
        let reference = NSCursor.arrow
        if cursor === reference { return true }
        guard cursor.hotSpot == reference.hotSpot, cursor.image.size == reference.image.size,
              let arrow, let pixels = silhouette(cursor.image) else { return false }
        var distance = 0
        for i in arrow.indices {
            distance += abs(Int(arrow[i]) - Int(pixels[i]))
            if distance > side * side * 3 { return false }
        }
        return true
    }

    private static func silhouette(_ image: NSImage) -> [UInt8]? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let base = context.data else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        return (0..<(side * side)).map { bytes[$0 * 4 + 3] }
    }
}

/// CGSCurrentCursorSeed is cheap but optional. Never infer hover from window,
/// pointer speed, button state or how long the mouse has been still.
struct CursorCache {
    private var lastSeed: Int32?
    private var nextPoll = -Double.infinity
    private var arrow = false

    mutating func isArrow(seed: Int32?, now: Double, read: () -> NSCursor?) -> Bool {
        guard seed != lastSeed || now >= nextPoll else { return arrow }
        lastSeed = seed
        let cursor = read()
        arrow = CursorShape.isArrow(cursor)
        // Retry transient nil and periodically validate the private seed on newer systems.
        nextPoll = now + (cursor == nil || seed == nil ? 1.0 / 30 : 1.0)
        return arrow
    }
}
