/// A window reaches the screen two refreshes after it is moved, so it always trails the hand.
/// This places it where the pointer will be a moment later. Slow, careful aiming is left exactly
/// alone, and a hand that brakes is believed at once, so the dot does not shoot past its target.
struct Lead {
    private static let ahead = 0.010
    private var past: [(t: Double, p: SIMD2<Double>)] = []

    /// Where the pointer is headed, in points; `p` itself while there is nothing to go by.
    mutating func forecast(_ p: SIMD2<Double>, _ now: Double) -> SIMD2<Double> {
        if let l = past.last, now <= l.t || now - l.t > 0.05 { past.removeAll(keepingCapacity: true) }
        past.append((now, p)); while now - past[0].t > 0.036 { past.removeFirst() }
        let n = past.count
        guard n >= 3 else { return p }
        let mid = past.reduce(0) { $0 + $1.t } / Double(n)
        var sum = SIMD2<Double>.zero, variance = 0.0
        for sample in past {
            let interval = sample.t - mid
            sum += interval * sample.p
            variance += interval * interval
        }
        guard variance > 0 else { return p }
        var v = sum / variance
        let newest = (p - past[n - 2].p) / max(now - past[n - 2].t, 1e-3), along = (v * newest).sum()
        if along <= 0 { return p }
        if (newest * newest).sum() < (v * v).sum() { v = newest }
        let speed = (v * v).sum().squareRoot(), k = min(max((speed - 80) / 320, 0), 1)
        // a pointer that is put somewhere else in one go is not a fast hand
        var step = v * Self.ahead * k * k * (3 - 2 * k)
        let far = (step * step).sum().squareRoot(); if far > 60 { step *= 60 / far }
        return p + step
    }
}
