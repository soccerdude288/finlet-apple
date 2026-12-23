import UIKit

// MARK: - BlurHash decoder
// Pure-Swift decoder for Jellyfin's `ImageBlurHashes` (the standard
// blurhash format, https://blurha.sh). Cards decode the item's hash into a
// tiny image and show the real artwork's blur instantly while the JPEG
// loads. iOS 16-safe, no dependencies.

public enum BlurHash {
    private static let alphabet = Array(
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~"
    )
    private static let charValues: [Character: Int] = {
        var map: [Character: Int] = [:]
        for (index, char) in alphabet.enumerated() { map[char] = index }
        return map
    }()

    /// Base-83 decode of a substring; nil on any foreign character.
    static func decode83(_ string: Substring) -> Int? {
        var value = 0
        for char in string {
            guard let digit = charValues[char] else { return nil }
            value = value * 83 + digit
        }
        return value
    }

    private static func sRGBToLinear(_ value: Int) -> Float {
        let v = Float(value) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func linearTosRGB(_ value: Float) -> UInt8 {
        let v = max(0, min(1, value))
        let scaled = v <= 0.0031308 ? v * 12.92 * 255 + 0.5 : (1.055 * pow(v, 1 / 2.4) - 0.055) * 255 + 0.5
        return UInt8(max(0, min(255, scaled)))
    }

    private static func signPow(_ value: Float, _ exp: Float) -> Float {
        copysign(pow(abs(value), exp), value)
    }

    /// Decode `hash` into a small RGB image (pixel dimensions `width` ×
    /// `height` — keep them tiny, ~32px; the renderer scales it up blurred
    /// by nature). Returns nil for malformed hashes.
    public static func decode(_ hash: String, width: Int, height: Int, punch: Float = 1) -> UIImage? {
        guard width > 0, height > 0, hash.count >= 6 else { return nil }
        let chars = Array(hash)
        guard let sizeFlag = decode83(Substring(String(chars[0]))) else { return nil }
        let componentsX = (sizeFlag % 9) + 1
        let componentsY = (sizeFlag / 9) + 1
        guard hash.count == 4 + 2 * componentsX * componentsY else { return nil }

        guard let quantisedMax = decode83(Substring(String(chars[1]))) else { return nil }
        let maxValue = Float(quantisedMax + 1) / 166

        var colors: [(Float, Float, Float)] = []
        colors.reserveCapacity(componentsX * componentsY)
        for i in 0..<(componentsX * componentsY) {
            if i == 0 {
                guard let value = decode83(Substring(String(chars[2..<6]))) else { return nil }
                colors.append((
                    sRGBToLinear(value >> 16),
                    sRGBToLinear((value >> 8) & 255),
                    sRGBToLinear(value & 255)
                ))
            } else {
                let start = 4 + i * 2
                guard let value = decode83(Substring(String(chars[start..<(start + 2)]))) else { return nil }
                colors.append((
                    signPow((Float(value / (19 * 19)) - 9) / 9, 2) * maxValue * punch,
                    signPow((Float((value / 19) % 19) - 9) / 9, 2) * maxValue * punch,
                    signPow((Float(value % 19) - 9) / 9, 2) * maxValue * punch
                ))
            }
        }

        // The DCT basis is separable — cos(πxi/w)·cos(πyj/h) — so precompute
        // two flat cosine tables instead of calling cos() per pixel per
        // component (~cX·w + cY·h ≈ 200 calls vs ~w·h·cX·cY ≈ 25k for a
        // 32×32 decode of a 5×4 hash).
        var cosX = [Float](repeating: 0, count: componentsX * width)
        for i in 0..<componentsX {
            for x in 0..<width {
                cosX[i * width + x] = cos(Float.pi * Float(x) * Float(i) / Float(width))
            }
        }
        var cosY = [Float](repeating: 0, count: componentsY * height)
        for j in 0..<componentsY {
            for y in 0..<height {
                cosY[j * height + y] = cos(Float.pi * Float(y) * Float(j) / Float(height))
            }
        }

        let bytesPerRow = width * 3
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for j in 0..<componentsY {
                    let cy = cosY[j * height + y]
                    for i in 0..<componentsX {
                        let basis = cosX[i * width + x] * cy
                        let color = colors[i + j * componentsX]
                        r += color.0 * basis
                        g += color.1 * basis
                        b += color.2 * basis
                    }
                }
                let offset = 3 * x + y * bytesPerRow
                pixels[offset] = linearTosRGB(r)
                pixels[offset + 1] = linearTosRGB(g)
                pixels[offset + 2] = linearTosRGB(b)
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 24,
                  bytesPerRow: bytesPerRow,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              )
        else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: Decode cache (cards re-render constantly; decode once per hash)

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // 32×32 RGB decodes are ~3 KB each — 500 caps the cache around
        // 1.5 MB while comfortably covering every hash a library shows.
        cache.countLimit = 500
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    /// Cached 32×32-class decode used by the artwork placeholder.
    public static func cachedImage(for hash: String) -> UIImage? {
        if let hit = cache.object(forKey: hash as NSString) { return hit }
        guard let image = decode(hash, width: 32, height: 32) else { return nil }
        cache.setObject(image, forKey: hash as NSString, cost: 32 * 32 * 4)
        return image
    }

    public static func purgeCache() { cache.removeAllObjects() }
}
