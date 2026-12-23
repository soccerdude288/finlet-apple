import Foundation

// Deterministic RNG for store cosmetics. Every solver random draw must come
// from one of these (never SystemRandomNumberGenerator), so a (catalog, seed)
// pair renders the identical store on every device, launch, and OS.

/// SplitMix64 (Steele/Lea — Vigna's reference implementation): 64 bits of
/// state, full period, and a two-line body — plenty for layout jitter, and
/// simple enough to pin with reference vectors in tests.
public struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
