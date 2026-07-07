/// Deterministic seeded RNG (SplitMix64). The Python reference uses NumPy's
/// PCG64; sequences differ, but all that matters is stable, seed-reproducible
/// stroke layouts, not matching NumPy bit-for-bit.
public struct PainterlyRNG: Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    public mutating func random() -> Float {
        Float(Double(nextUInt64() >> 11) * 0x1.0p-53)
    }

    /// Uniform in [lo, hi).
    public mutating func uniform(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * random()
    }

    /// Uniform integer in [0, bound).
    public mutating func integer(below bound: Int) -> Int {
        Int(nextUInt64() % UInt64(bound))
    }
}
