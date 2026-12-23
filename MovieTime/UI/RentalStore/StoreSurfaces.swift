import CoreGraphics
import Foundation
import simd

#if canImport(RealityKit)
import RealityKit
import UIKit

// MARK: - Store surfaces
// Everything the store is MADE of, kept apart from how it is assembled
// (StoreSceneBuilder). Three pieces:
//
// 1. Procedural, tileable textures (color + normal map), drawn once per
//    process at 512 px and repeated in world space. The previous renderer
//    stretched one 48 px/m image over each whole surface, which is why the
//    room looked blurry and flat at 4K; small repeating tiles stay crisp at
//    any distance and the normal maps give grooves and fibre something to
//    catch the light with.
// 2. A drawn equirectangular environment (warm ceiling, lamp panels, dark
//    floor) that becomes the image-based light — the soft fill and the
//    specular reflections on glossy cases come from it.
// 3. StoreMeshBatch: static geometry (room, shelving, fixtures) is merged
//    into one mesh per material, so a store with a few hundred shelf parts
//    costs a handful of draw calls. Boxes get a small bevel whose normals
//    blend between faces — the cheap trick that makes edges catch light
//    instead of reading as hard polygons.
//
// Still zero bundled assets: every pixel is drawn here.

/// One shared material for static geometry. Batches are keyed by this.
enum StoreSurface: Hashable {
    case carpet
    case wall
    case ceiling
    case slatwall
    case wood
    /// The same maple with its grain turned to run up tall, narrow pieces.
    case woodUpright
    case charcoal
    case metal
    case darkMetal
    case laminate
    /// Ceiling light panels — bright emissive, the source of the bloom.
    case lamp
    /// The troffer's metal surround (never casts: it sits on the ceiling).
    case lampFrame
    /// Warm light line on a header that belongs to no section.
    case headerLight
    /// Section-colored emissive accent along a bay header.
    case accent(StoreSection)

    /// World meters one texture repeat covers (u, v). Box-mapped UVs divide
    /// world coordinates by this, so adjoining pieces tile seamlessly.
    var tileMeters: SIMD2<Float> {
        switch self {
        case .carpet: return SIMD2(1, 1)
        case .wall: return SIMD2(2, StoreTextureArt.wallTextureHeight)
        case .ceiling: return SIMD2(1.2, 1.2)
        case .slatwall: return SIMD2(1, 1)
        case .wood: return SIMD2(1, 1)
        default: return SIMD2(1, 1)
        }
    }
}

@available(iOS 26.0, tvOS 26.0, *)
@MainActor
final class StoreSurfaces {
    static let shared = StoreSurfaces()

    private struct TextureSet {
        let color: TextureResource
        let normal: TextureResource?
    }

    private enum TextureKey: Hashable, CaseIterable {
        case carpet, wall, ceiling, slatwall, wood
    }

    private var textures: [TextureKey: TextureSet] = [:]
    private(set) var environment: EnvironmentResource?
    private(set) var nightGlass: TextureResource?
    private var loading: Task<Void, Never>?

    /// True once textures and environment exist; materials made before
    /// that are flat-color stand-ins that `material(for:)` upgrades.
    var isReady: Bool { loading != nil && !textures.isEmpty && environment != nil }

    /// Draws everything once per process. Pixel work runs off the main
    /// actor; only the GPU resource creation comes back to it.
    func prepare() async {
        if loading == nil {
            loading = Task { await load() }
        }
        await loading?.value
    }

    private func load() async {
        let drawn = await Task.detached(priority: .userInitiated) {
            StoreTextureArt.drawAll()
        }.value
        for (key, images) in [
            (TextureKey.carpet, drawn.carpet), (.wall, drawn.wall),
            (.ceiling, drawn.ceiling), (.slatwall, drawn.slatwall),
            (.wood, drawn.wood),
        ] {
            guard let color = images.color,
                  let colorTexture = try? await TextureResource(
                    image: color, options: .init(semantic: .color))
            else { continue }
            var normalTexture: TextureResource?
            if let normal = images.normal {
                normalTexture = try? await TextureResource(
                    image: normal, options: .init(semantic: .normal))
            }
            textures[key] = TextureSet(color: colorTexture, normal: normalTexture)
        }
        if let night = drawn.night {
            nightGlass = try? await TextureResource(image: night, options: .init(semantic: .color))
        }
        if let equirect = drawn.environment {
            environment = try? await EnvironmentResource(equirectangular: equirect)
        }
    }

    // MARK: Materials

    /// Repeat in both directions with trilinear + anisotropic filtering, so
    /// floor and ceiling stay sharp at grazing angles down a long aisle.
    private static func tiled(_ resource: TextureResource) -> MaterialParameters.Texture {
        var texture = MaterialParameters.Texture(resource)
        let descriptor = MTLSamplerDescriptor()
        descriptor.sAddressMode = .repeat
        descriptor.tAddressMode = .repeat
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        descriptor.mipFilter = .linear
        descriptor.maxAnisotropy = 8
        texture.sampler = .init(descriptor)
        return texture
    }

    private func textured(
        _ key: TextureKey, fallback: UIColor, roughness: Float,
        normalScale: Float = 1
    ) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.roughness = .init(floatLiteral: roughness)
        material.metallic = 0.0
        if let set = textures[key] {
            material.baseColor = .init(tint: .white, texture: Self.tiled(set.color))
            if let normal = set.normal {
                material.normal = .init(texture: Self.tiled(normal))
            }
        } else {
            material.baseColor = .init(tint: fallback)
        }
        return material
    }

    private static func plain(
        _ color: UIColor, roughness: Float, metallic: Float = 0, clearcoat: Float = 0
    ) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.roughness = .init(floatLiteral: roughness)
        material.metallic = .init(floatLiteral: metallic)
        if clearcoat > 0 {
            material.clearcoat = .init(floatLiteral: clearcoat)
            material.clearcoatRoughness = 0.15
        }
        return material
    }

    private static func glowing(_ color: UIColor, intensity: Float) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.emissiveColor = .init(color: color)
        material.emissiveIntensity = intensity
        material.roughness = 0.6
        return material
    }

    func material(for surface: StoreSurface) -> any RealityKit.Material {
        switch surface {
        case .carpet:
            return textured(.carpet, fallback: StorePalette.carpet, roughness: 1)
        case .wall:
            return textured(.wall, fallback: StorePalette.paint, roughness: 0.85)
        case .ceiling:
            // The ceiling only ever sees the dark lower half of the
            // environment; a whisper of emissive stands in for the bounce
            // light a real white ceiling gets from the lamps beside it.
            var material = textured(.ceiling, fallback: StorePalette.ceiling, roughness: 0.95)
            if let set = textures[.ceiling] {
                material.emissiveColor = .init(color: .white, texture: Self.tiled(set.color))
                material.emissiveIntensity = 0.32
            }
            return material
        case .slatwall:
            return textured(.slatwall, fallback: StorePalette.slatwall, roughness: 0.55)
        case .wood:
            var material = textured(.wood, fallback: StorePalette.maple, roughness: 0.5)
            material.clearcoat = 0.4
            material.clearcoatRoughness = 0.25
            return material
        case .woodUpright:
            guard var material = material(for: .wood) as? PhysicallyBasedMaterial else {
                return material(for: .wood)
            }
            material.textureCoordinateTransform = .init(rotation: .pi / 2)
            return material
        case .charcoal:
            return Self.plain(StorePalette.charcoal, roughness: 0.55)
        case .metal:
            return Self.plain(StorePalette.steel, roughness: 0.32, metallic: 1)
        case .darkMetal:
            return Self.plain(StorePalette.gunmetal, roughness: 0.4, metallic: 0.9)
        case .laminate:
            return Self.plain(StorePalette.teal, roughness: 0.35, clearcoat: 0.5)
        case .lampFrame:
            return Self.plain(UIColor(white: 0.82, alpha: 1), roughness: 0.4, metallic: 0.6)
        case .lamp:
            return Self.glowing(StorePalette.lampWhite, intensity: 2.6)
        case .headerLight:
            return Self.glowing(StorePalette.ledWarm, intensity: 1.4)
        case .accent(let section):
            return Self.glowing(StorePalette.signColor(for: section), intensity: 1.1)
        }
    }
}

// MARK: - Palette

/// The store's colors in one place. Same 90s identity as before (teal,
/// maroon, navy carpet, warm paint) but richer and less saturated, so the
/// lighting rather than flat paint does the work.
enum StorePalette {
    static let carpet = UIColor(red: 0.10, green: 0.13, blue: 0.22, alpha: 1)
    static let paint = UIColor(red: 0.88, green: 0.85, blue: 0.79, alpha: 1)
    static let ceiling = UIColor(red: 0.86, green: 0.85, blue: 0.82, alpha: 1)
    static let slatwall = UIColor(red: 0.11, green: 0.15, blue: 0.27, alpha: 1)
    static let maple = UIColor(red: 0.70, green: 0.52, blue: 0.34, alpha: 1)
    static let charcoal = UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1)
    static let steel = UIColor(red: 0.72, green: 0.73, blue: 0.75, alpha: 1)
    static let gunmetal = UIColor(red: 0.16, green: 0.17, blue: 0.19, alpha: 1)
    static let teal = UIColor(red: 0.13, green: 0.43, blue: 0.43, alpha: 1)
    static let maroon = UIColor(red: 0.55, green: 0.15, blue: 0.21, alpha: 1)
    static let wainscot = UIColor(red: 0.09, green: 0.27, blue: 0.30, alpha: 1)
    static let lampWhite = UIColor(red: 1.0, green: 0.97, blue: 0.90, alpha: 1)
    static let ledWarm = UIColor(red: 1.0, green: 0.86, blue: 0.62, alpha: 1)
    static let caseBlack = UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
    static let highlight = UIColor(red: 1.0, green: 0.78, blue: 0.36, alpha: 1)

    /// Section colors, keyed off the section for stable identity ("Horror
    /// is the maroon sign"). Used by the hanging signs and the header
    /// accent strip, so a whole run reads as one section.
    static func signColor(for section: StoreSection) -> UIColor {
        switch section {
        case .newReleases: return UIColor(red: 0.86, green: 0.18, blue: 0.16, alpha: 1)
        case .returns: return UIColor(red: 0.40, green: 0.44, blue: 0.52, alpha: 1)
        case .kids: return UIColor(red: 0.98, green: 0.62, blue: 0.16, alpha: 1)
        case .horror: return UIColor(red: 0.62, green: 0.12, blue: 0.20, alpha: 1)
        case .action: return UIColor(red: 0.90, green: 0.34, blue: 0.14, alpha: 1)
        case .sciFiFantasy: return UIColor(red: 0.30, green: 0.40, blue: 0.86, alpha: 1)
        case .comedy: return UIColor(red: 0.96, green: 0.76, blue: 0.16, alpha: 1)
        case .thriller: return UIColor(red: 0.46, green: 0.30, blue: 0.70, alpha: 1)
        case .romance: return UIColor(red: 0.90, green: 0.38, blue: 0.60, alpha: 1)
        case .drama: return UIColor(red: 0.14, green: 0.60, blue: 0.58, alpha: 1)
        case .documentary: return UIColor(red: 0.36, green: 0.62, blue: 0.36, alpha: 1)
        case .classics: return UIColor(red: 0.74, green: 0.60, blue: 0.36, alpha: 1)
        case .tvShows: return UIColor(red: 0.20, green: 0.66, blue: 0.86, alpha: 1)
        case .staffPicks: return UIColor(red: 0.62, green: 0.36, blue: 0.82, alpha: 1)
        case .catalog: return UIColor(red: 0.42, green: 0.48, blue: 0.58, alpha: 1)
        }
    }
}

// MARK: - Procedural art

/// Pure pixel work, safe off the main actor. Each surface is a heightfield
/// plus a color field over a periodic lattice, so every texture tiles with
/// no seam.
enum StoreTextureArt {
    /// The wall texture is authored for this height (the solver's room
    /// height); taller rooms stretch the paint, which is harmless.
    static let wallTextureHeight: Float = 3.0

    struct Images: @unchecked Sendable {
        var color: CGImage?
        var normal: CGImage?
    }

    struct All: @unchecked Sendable {
        var carpet = Images()
        var wall = Images()
        var ceiling = Images()
        var slatwall = Images()
        var wood = Images()
        var night: CGImage?
        var environment: CGImage?
    }

    static func drawAll() -> All {
        var all = All()
        all.carpet = carpet()
        all.wall = wall()
        all.ceiling = ceiling()
        all.slatwall = slatwall()
        all.wood = wood()
        all.night = nightStreet()
        all.environment = environment()
        return all
    }

    // MARK: Canvas

    /// Linear RGB float canvas, converted to 8-bit sRGB-ish on output.
    struct Canvas {
        let width: Int
        let height: Int
        var pixels: [SIMD3<Float>]
        var heightField: [Float]

        init(width: Int, height: Int, fill: SIMD3<Float>) {
            self.width = width
            self.height = height
            pixels = Array(repeating: fill, count: width * height)
            heightField = Array(repeating: 1, count: width * height)
        }

        subscript(x: Int, y: Int) -> SIMD3<Float> {
            get { pixels[y * width + x] }
            set { pixels[y * width + x] = newValue }
        }

        func colorImage() -> CGImage? {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for i in 0..<(width * height) {
                let c = simd_clamp(pixels[i], .zero, .one)
                bytes[i * 4] = UInt8(c.x * 255)
                bytes[i * 4 + 1] = UInt8(c.y * 255)
                bytes[i * 4 + 2] = UInt8(c.z * 255)
            }
            return StoreTextureArt.image(bytes: bytes, width: width, height: height)
        }

        /// Tangent-space normal map from the heightfield (wrapping, so it
        /// tiles). `strength` is the slope scale in texels.
        func normalImage(strength: Float) -> CGImage? {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let l = heightField[y * width + (x - 1 + width) % width]
                    let r = heightField[y * width + (x + 1) % width]
                    let u = heightField[((y - 1 + height) % height) * width + x]
                    let d = heightField[((y + 1) % height) * width + x]
                    // Image y runs down; tangent-space +Y is up the texture.
                    let n = simd_normalize(SIMD3<Float>((l - r) * strength, (d - u) * strength, 1))
                    let i = (y * width + x) * 4
                    bytes[i] = UInt8((n.x * 0.5 + 0.5) * 255)
                    bytes[i + 1] = UInt8((n.y * 0.5 + 0.5) * 255)
                    bytes[i + 2] = UInt8((n.z * 0.5 + 0.5) * 255)
                }
            }
            return StoreTextureArt.image(bytes: bytes, width: width, height: height)
        }
    }

    static func image(bytes: [UInt8], width: Int, height: Int, alpha: Bool = false) -> CGImage? {
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: (alpha
                ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Noise

    /// Hash of an integer lattice point → [0, 1).
    static func lattice(_ x: Int, _ y: Int, _ seed: UInt64) -> Float {
        var h = UInt64(bitPattern: Int64(x)) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(bitPattern: Int64(y)) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= seed &* 0x1656_67B1_9E37_79F9
        h = (h ^ (h >> 29)) &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 32
        return Float(h & 0xFFFFFF) / Float(0x1000000)
    }

    /// Smooth value noise on a lattice that wraps every `period` cells, so
    /// the result tiles. u, v in [0, 1) across the texture.
    static func noise(_ u: Float, _ v: Float, period: SIMD2<Int>, seed: UInt64) -> Float {
        let x = u * Float(period.x)
        let y = v * Float(period.y)
        let x0 = Int(floor(x)), y0 = Int(floor(y))
        let fx = x - Float(x0), fy = y - Float(y0)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        func at(_ i: Int, _ j: Int) -> Float {
            lattice(((i % period.x) + period.x) % period.x, ((j % period.y) + period.y) % period.y, seed)
        }
        let a = at(x0, y0), b = at(x0 + 1, y0)
        let c = at(x0, y0 + 1), d = at(x0 + 1, y0 + 1)
        return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
    }

    static func fbm(_ u: Float, _ v: Float, period: SIMD2<Int>, octaves: Int, seed: UInt64) -> Float {
        var sum: Float = 0, amplitude: Float = 0.5, total: Float = 0
        var p = period
        for o in 0..<octaves {
            sum += noise(u, v, period: p, seed: seed &+ UInt64(o)) * amplitude
            total += amplitude
            amplitude *= 0.5
            p &*= 2
        }
        return sum / total
    }

    static func rgb(_ color: UIColor) -> SIMD3<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD3(Float(r), Float(g), Float(b))
    }

    // MARK: Surfaces

    /// Commercial loop-pile carpet: navy with a faint 90s confetti fleck and
    /// fibre-scale noise in both color and height.
    static func carpet() -> Images {
        let size = 512
        var canvas = Canvas(width: size, height: size, fill: rgb(StorePalette.carpet))
        var rng = SplitMix64(seed: 0xCA4)
        for y in 0..<size {
            for x in 0..<size {
                let u = Float(x) / Float(size), v = Float(y) / Float(size)
                let broad = fbm(u, v, period: SIMD2(6, 6), octaves: 3, seed: 11) - 0.5
                let fibre = Float(rng.next() & 0xFF) / 255 - 0.5
                let tone = 1 + broad * 0.16 + fibre * 0.14
                canvas[x, y] = canvas[x, y] * tone
                canvas.heightField[y * size + x] = fibre * 0.6 + broad
            }
        }
        let flecks: [SIMD3<Float>] = [
            SIMD3(0.20, 0.58, 0.60), SIMD3(0.66, 0.24, 0.48),
            SIMD3(0.84, 0.64, 0.26), SIMD3(0.34, 0.46, 0.80),
        ]
        for _ in 0..<1400 {
            let cx = Int(rng.next() % UInt64(size)), cy = Int(rng.next() % UInt64(size))
            let color = flecks[Int(rng.next() % UInt64(flecks.count))]
            let length = 1 + Int(rng.next() % 3)
            let horizontal = rng.next() & 1 == 0
            for k in 0..<length {
                let x = (cx + (horizontal ? k : 0)) % size
                let y = (cy + (horizontal ? 0 : k)) % size
                canvas[x, y] = simd_mix(canvas[x, y], color, SIMD3(repeating: 0.55))
            }
        }
        return Images(color: canvas.colorImage(), normal: canvas.normalImage(strength: 2.2))
    }

    /// One 2 m × 3 m wall repeat, floor at the bottom of the image: dark
    /// baseboard, teal beadboard wainscot, maple chair rail, warm paint, the
    /// teal-and-maroon accent band, and baked occlusion at floor and ceiling.
    static func wall() -> Images {
        let w = 512, h = 768
        let height = StoreTextureArt.wallTextureHeight
        var canvas = Canvas(width: w, height: h, fill: rgb(StorePalette.paint))
        let paint = rgb(StorePalette.paint)
        let wainscot = rgb(StorePalette.wainscot)
        let maple = rgb(StorePalette.maple)
        let teal = rgb(StorePalette.teal)
        let maroon = rgb(StorePalette.maroon)
        let charcoal = rgb(StorePalette.charcoal)
        for y in 0..<h {
            // Meters above the floor for this texel row.
            let m = (1 - (Float(y) + 0.5) / Float(h)) * height
            for x in 0..<w {
                let u = Float(x) / Float(w), v = Float(y) / Float(h)
                var color: SIMD3<Float>
                var bump: Float = 1
                if m < 0.12 {
                    color = charcoal
                    bump = 1.2
                } else if m < 1.0 {
                    color = wainscot
                    // Beadboard grooves every 10 cm.
                    let groove = (u * 20).truncatingRemainder(dividingBy: 1)
                    if groove < 0.06 {
                        color *= 0.55
                        bump = 0.4
                    }
                } else if m < 1.06 {
                    color = maple
                    bump = 1.6
                } else if m >= 2.30 && m < 2.42 {
                    color = teal
                } else if m >= 2.44 && m < 2.47 {
                    color = maroon
                } else {
                    color = paint
                }
                let roller = fbm(u, v, period: SIMD2(8, 12), octaves: 3, seed: 21) - 0.5
                color *= 1 + roller * 0.05
                // Baked occlusion into the floor and ceiling corners.
                let floorAO = 1 - 0.30 * max(0, 1 - m / 0.35)
                let ceilingAO = 1 - 0.22 * max(0, 1 - (height - m) / 0.30)
                canvas[x, y] = color * floorAO * ceilingAO
                canvas.heightField[y * w + x] = bump + roller * 0.2
            }
        }
        return Images(color: canvas.colorImage(), normal: canvas.normalImage(strength: 2.5))
    }

    /// Acoustic drop-ceiling: 60 cm tiles (2 × 2 per repeat) with fissure
    /// speckle, recessed into a light T-bar grid.
    static func ceiling() -> Images {
        let size = 512
        var canvas = Canvas(width: size, height: size, fill: rgb(StorePalette.ceiling))
        var rng = SplitMix64(seed: 0xCE1)
        let bar = Float(0.018)
        for y in 0..<size {
            for x in 0..<size {
                let u = Float(x) / Float(size), v = Float(y) / Float(size)
                let tu = (u * 2).truncatingRemainder(dividingBy: 1)
                let tv = (v * 2).truncatingRemainder(dividingBy: 1)
                let edge = min(min(tu, 1 - tu), min(tv, 1 - tv))
                var color = canvas[x, y]
                var bump: Float
                if edge < bar {
                    color = SIMD3(0.90, 0.90, 0.88)
                    bump = 1
                } else {
                    let speckle = fbm(u, v, period: SIMD2(48, 48), octaves: 2, seed: 31)
                    let grain = Float(rng.next() & 0xFF) / 255
                    color *= 0.94 + grain * 0.06 - (speckle > 0.68 ? 0.10 : 0)
                    // Tiles sit a little above the grid, bevelled at the edge.
                    bump = 0.6 + min(1, (edge - bar) / 0.03) * 0.3 + grain * 0.05
                }
                canvas[x, y] = color
                canvas.heightField[y * size + x] = bump
            }
        }
        return Images(color: canvas.colorImage(), normal: canvas.normalImage(strength: 3))
    }

    /// Retail slatwall: horizontal grooves every 10 cm in a dark panel —
    /// the backdrop that makes the covers pop.
    static func slatwall() -> Images {
        let size = 512
        var canvas = Canvas(width: size, height: size, fill: rgb(StorePalette.slatwall))
        for y in 0..<size {
            let v = Float(y) / Float(size)
            let phase = (v * 10).truncatingRemainder(dividingBy: 1)
            for x in 0..<size {
                let u = Float(x) / Float(size)
                let grain = fbm(u, v, period: SIMD2(4, 32), octaves: 2, seed: 41) - 0.5
                var color = canvas[x, y] * (1 + grain * 0.08)
                var bump: Float = 1
                if phase < 0.10 {
                    color *= 0.35
                    bump = 0
                } else if phase < 0.13 {
                    bump = 0.5
                }
                canvas[x, y] = color
                canvas.heightField[y * size + x] = bump
            }
        }
        return Images(color: canvas.colorImage(), normal: canvas.normalImage(strength: 4))
    }

    /// Clear-finished maple: long horizontal grain streaks.
    static func wood() -> Images {
        let size = 512
        var canvas = Canvas(width: size, height: size, fill: rgb(StorePalette.maple))
        let dark = rgb(StorePalette.maple) * 0.88
        for y in 0..<size {
            for x in 0..<size {
                let u = Float(x) / Float(size), v = Float(y) / Float(size)
                let warp = fbm(u, v, period: SIMD2(2, 4), octaves: 2, seed: 51)
                let streak = fbm(u + warp * 0.2, v, period: SIMD2(2, 96), octaves: 3, seed: 52)
                let t = simd_smoothstep(Float(0.25), Float(0.85), streak)
                canvas[x, y] = simd_mix(canvas[x, y], dark, SIMD3(repeating: t))
                canvas.heightField[y * size + x] = 1 - t * 0.2
            }
        }
        return Images(color: canvas.colorImage(), normal: canvas.normalImage(strength: 0.8))
    }

    /// What the glass door shows: a night street — deep blue sky, the warm
    /// sodium glow of the strip-mall lot, and out-of-focus lights.
    static func nightStreet() -> CGImage? {
        let w = 256, h = 512
        var canvas = Canvas(width: w, height: h, fill: .zero)
        let sky = SIMD3<Float>(0.03, 0.05, 0.12)
        let glow = SIMD3<Float>(0.55, 0.32, 0.12)
        for y in 0..<h {
            let t = Float(y) / Float(h)
            let ground = simd_smoothstep(Float(0.55), Float(0.95), t)
            for x in 0..<w {
                canvas[x, y] = simd_mix(sky, glow, SIMD3(repeating: ground * 0.6))
            }
        }
        var rng = SplitMix64(seed: 0xD00)
        for _ in 0..<26 {
            let cx = Float(rng.next() % UInt64(w))
            let cy = Float(h) * (0.55 + Float(rng.next() % 100) / 100 * 0.25)
            let radius = 6 + Float(rng.next() % 14)
            let warm = rng.next() % 3 != 0
            let color: SIMD3<Float> = warm ? SIMD3(1.0, 0.72, 0.40) : SIMD3(0.70, 0.85, 1.0)
            for y in max(0, Int(cy - radius))..<min(h, Int(cy + radius)) {
                for x in max(0, Int(cx - radius))..<min(w, Int(cx + radius)) {
                    let d = simd_length(SIMD2(Float(x) - cx, Float(y) - cy)) / radius
                    guard d < 1 else { continue }
                    let a = (1 - d * d) * 0.35
                    canvas[x, y] = canvas[x, y] + color * a
                }
            }
        }
        return canvas.colorImage()
    }

    /// The image-based light: an equirectangular "inside a lit store".
    /// Upper hemisphere is warm ceiling with rows of lamp panels (the
    /// highlights you see sliding across glossy cases), the horizon is
    /// warm wall, the lower hemisphere dark carpet.
    static func environment() -> CGImage? {
        let w = 512, h = 256
        var canvas = Canvas(width: w, height: h, fill: .zero)
        let ceiling = SIMD3<Float>(0.62, 0.60, 0.56)
        let wall = SIMD3<Float>(0.58, 0.54, 0.48)
        let floor = SIMD3<Float>(0.07, 0.08, 0.13)
        for y in 0..<h {
            // Elevation: +1 at the zenith (top row), −1 at the nadir.
            let elevation = 1 - 2 * (Float(y) + 0.5) / Float(h)
            for x in 0..<w {
                var color: SIMD3<Float>
                if elevation > 0.15 {
                    color = ceiling
                    // Lamp panels: a grid in azimuth × elevation.
                    let az = Float(x) / Float(w) * 12
                    let el = elevation * 6
                    let inPanelAz = az.truncatingRemainder(dividingBy: 1) < 0.35
                    let inPanelEl = el.truncatingRemainder(dividingBy: 1) < 0.45
                    if inPanelAz && inPanelEl && elevation > 0.3 {
                        color = SIMD3(1, 0.97, 0.9)
                    }
                } else if elevation > -0.12 {
                    color = wall
                } else {
                    color = floor
                }
                canvas[x, y] = color
            }
        }
        return canvas.colorImage()
    }
}

// MARK: - Static geometry batching

/// Accumulates axis-aligned bevelled boxes for one material and emits them
/// as a single mesh. Every static piece of the store is an axis-aligned box
/// (the solver only places runs along X or Z), so this covers the room,
/// shelving and fixture bodies.
@available(iOS 26.0, tvOS 26.0, *)
struct StoreMeshBatch {
    private(set) var positions: [SIMD3<Float>] = []
    private(set) var normals: [SIMD3<Float>] = []
    private(set) var tangents: [SIMD3<Float>] = []
    private(set) var bitangents: [SIMD3<Float>] = []
    private(set) var uvs: [SIMD2<Float>] = []
    private(set) var indices: [UInt32] = []

    let tile: SIMD2<Float>

    init(surface: StoreSurface) {
        tile = surface.tileMeters
    }

    var isEmpty: Bool { indices.isEmpty }

    /// Adds a box from its min/max corners.
    mutating func add(min lo: SIMD3<Float>, max hi: SIMD3<Float>, bevel: Float = 0) {
        add(center: (lo + hi) / 2, size: hi - lo, bevel: bevel)
    }

    /// Adds a box. `bevel` (m) chamfers every edge and corner; the strip
    /// normals blend between the two faces so the edge shades as rounded.
    mutating func add(center: SIMD3<Float>, size: SIMD3<Float>, bevel: Float = 0) {
        let h = size / 2
        let r = Swift.max(0, Swift.min(bevel, Swift.min(h.x, Swift.min(h.y, h.z)) * 0.9))

        func axis(_ a: Int) -> SIMD3<Float> {
            var v = SIMD3<Float>.zero
            v[a] = 1
            return v
        }
        /// A vertex on face (a, s), pushed toward the corner given by the
        /// signs on the two tangent axes (the face axis's entry is ignored).
        func vertex(face a: Int, sign s: Float, toward signs: SIMD3<Float>) -> UInt32 {
            var p = signs * (h - SIMD3(repeating: r))
            p[a] = s * h[a]
            let world = center + p
            // Box mapping: project onto the face plane's two axes.
            let ua = a == 0 ? 2 : 0
            let va = a == 1 ? 2 : 1
            let uv = SIMD2(world[ua] / tile.x, world[va] / tile.y)
            positions.append(world)
            normals.append(axis(a) * s)
            tangents.append(axis(ua))
            bitangents.append(axis(va))
            uvs.append(uv)
            return UInt32(positions.count - 1)
        }
        func triangle(_ i0: UInt32, _ i1: UInt32, _ i2: UInt32, outward: SIMD3<Float>) {
            let p0 = positions[Int(i0)], p1 = positions[Int(i1)], p2 = positions[Int(i2)]
            if simd_dot(simd_cross(p1 - p0, p2 - p0), outward) >= 0 {
                indices.append(contentsOf: [i0, i1, i2])
            } else {
                indices.append(contentsOf: [i0, i2, i1])
            }
        }
        func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32, outward: SIMD3<Float>) {
            // Perimeter order.
            triangle(a, b, c, outward: outward)
            triangle(a, c, d, outward: outward)
        }

        // Faces.
        for a in 0..<3 {
            let t1 = a == 0 ? 1 : 0
            let t2 = a == 2 ? 1 : 2
            for s: Float in [-1, 1] {
                func corner(_ x: Float, _ y: Float) -> UInt32 {
                    var signs = SIMD3<Float>.zero
                    signs[t1] = x
                    signs[t2] = y
                    return vertex(face: a, sign: s, toward: signs)
                }
                quad(corner(-1, -1), corner(1, -1), corner(1, 1), corner(-1, 1), outward: axis(a) * s)
            }
        }
        guard r > 0 else { return }
        // Edge strips between each pair of adjacent faces.
        for a in 0..<3 {
            for b in (a + 1)..<3 {
                let c = 3 - a - b
                for sa: Float in [-1, 1] {
                    for sb: Float in [-1, 1] {
                        func signs(_ sc: Float) -> SIMD3<Float> {
                            var v = SIMD3<Float>.zero
                            v[a] = sa
                            v[b] = sb
                            v[c] = sc
                            return v
                        }
                        quad(vertex(face: a, sign: sa, toward: signs(-1)),
                             vertex(face: a, sign: sa, toward: signs(1)),
                             vertex(face: b, sign: sb, toward: signs(1)),
                             vertex(face: b, sign: sb, toward: signs(-1)),
                             outward: simd_normalize(axis(a) * sa + axis(b) * sb))
                    }
                }
            }
        }
        // Corner triangles.
        for sx: Float in [-1, 1] {
            for sy: Float in [-1, 1] {
                for sz: Float in [-1, 1] {
                    let signs = SIMD3(sx, sy, sz)
                    triangle(vertex(face: 0, sign: sx, toward: signs),
                             vertex(face: 1, sign: sy, toward: signs),
                             vertex(face: 2, sign: sz, toward: signs),
                             outward: simd_normalize(signs))
                }
            }
        }
    }

    func descriptor(name: String) -> MeshDescriptor? {
        guard !isEmpty else { return nil }
        var descriptor = MeshDescriptor(name: name)
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        descriptor[MeshBuffers.tangents] = MeshBuffer(tangents)
        descriptor[MeshBuffers.bitangents] = MeshBuffer(bitangents)
        descriptor.primitives = .triangles(indices)
        return descriptor
    }
}

#endif
