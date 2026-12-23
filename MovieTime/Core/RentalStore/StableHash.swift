import Foundation

// Process-stable 64-bit hashing for the layout pipeline. Swift's Hasher is
// deliberately seeded per-process, so anything that must agree across
// launches or devices (contentHash, seed derivation) can never touch it.
// Same FNV-1a as UI/Components/Artwork.swift's free function — identical
// input gives identical values, so Artwork can delegate here later.
public enum StableHash {
    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    /// FNV-1a 64 over the string's UTF-8 bytes.
    public static func hash(_ string: String) -> UInt64 {
        var hash = offsetBasis
        for byte in string.utf8 {
            hash = (hash ^ UInt64(byte)) &* prime
        }
        return hash
    }

    /// Order-sensitive fold of pre-hashed values (each value's 8 little-endian
    /// bytes through the same FNV-1a stream) — for composite keys like
    /// `[seed] + entry hashes`. Empty input returns the offset basis.
    public static func hash(combining values: [UInt64]) -> UInt64 {
        var hash = offsetBasis
        for value in values {
            var v = value
            for _ in 0..<8 {
                hash = (hash ^ (v & 0xff)) &* prime
                v >>= 8
            }
        }
        return hash
    }
}
