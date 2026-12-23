import CoreGraphics
import Foundation
import simd

#if canImport(RealityKit)
import RealityKit
import UIKit

// MARK: - RealityKit scene builder
// The dumb-renderer conformance: turns a value-type StoreBlueprint into
// entities and never makes a decision the Core math didn't already make. No
// CollisionComponents, no engine raycasts — collision and picking are pure
// AABB math upstream, so entities here are purely visual.
//
// Look (2026-10 visual pass): physically based materials under one light
// rig — an image-based light drawn in StoreSurfaces for fill and glossy
// reflections, plus one shadow-casting overhead key so shelves and boxes sit
// on the floor. Emissive lamp panels, lightbox signs and header light lines
// give the bloom pass (StorePostProcess) something to glow. Static geometry
// is batched into one mesh per material (StoreMeshBatch); only things that
// move or carry their own texture (boxes, posters, sign faces, glass) are
// separate entities.
//
// A class because poster swaps land
// asynchronously and highlight moves need to restore prior state — both
// require identity that outlives a single build pass.

@available(iOS 26.0, tvOS 26.0, *)
@MainActor
public final class StoreSceneBuilder: StoreRenderer {

    /// Everything the builder creates hangs off this one entity; the hosting
    /// view adds it to RealityView content once and never touches children.
    public let root = Entity()

    private struct BoxRecord {
        let box: ModelEntity
        let face: ModelEntity
        let facing: SIMD3<Float>
        let baseTransform: Transform
    }

    private var boxes: [String: BoxRecord] = [:]
    private var highlightedID: String?
    /// Monotonic per-item stamp: async TextureResource creation can complete
    /// out of order (blurhash task racing the real poster task), and the last
    /// CALL — not the last COMPLETION — must win.
    private var posterGeneration: [String: Int] = [:]
    /// The texture each face currently shows, so a highlight change can
    /// rebuild its material with a different glow.
    private var posterTextures: [String: TextureResource] = [:]
    /// Build stamp: texture tasks from a previous build must never land on a
    /// rebuilt scene's entities.
    private var buildGeneration = 0
    /// Batched static meshes, re-materialed once the surface textures exist.
    private var staticEntities: [(entity: ModelEntity, surface: StoreSurface)] = []
    /// Holds the ImageBasedLightComponent every model receives from.
    private let lightProbe = Entity()
    private var caseMeshes: [SIMD3<Int32>: MeshResource] = [:]
    private var faceMeshes: [SIMD2<Int32>: MeshResource] = [:]
    private let surfaces = StoreSurfaces.shared
    /// The current room's ceiling, for drop rods.
    private var ceilingY: Float = 3
    /// Top of each shelving unit by collider index, so signs hang clear.
    private var headerTops: [Int: Float] = [:]

    public init() {}

    /// RealityKit sets up each material type the first time one is made —
    /// on the simulator about 0.7 s for unlit and 0.3 s for physically based
    /// — and the store would otherwise pay that inside build(). Called while
    /// the catalog request is still in flight, so the cost hides behind the
    /// network instead of extending the load. Also starts drawing the
    /// surface textures.
    public static func prewarm() {
        _ = restingCase
        _ = restingPlaceholder
        _ = UnlitMaterial(color: .black)
        var transparent = PhysicallyBasedMaterial()
        transparent.blending = .transparent(opacity: 0.5)
        _ = transparent
        _ = StoreSurfaces.shared.material(for: .lamp)
        Task { await StoreSurfaces.shared.prepare() }
    }

    /// Shared resting-state materials: one instance for every box instead
    /// of one each.
    private static let restingCase = caseMaterial(highlighted: false)
    private static let restingPlaceholder = placeholderFace(highlighted: false)

    // MARK: Tunables

    private static let wallThickness: Float = 0.05
    private static let highlightScale: Float = 1.06
    private static let highlightLift: Float = 0.06
    /// Covers sit a touch below full brightness so the highlighted one
    /// visibly steps up.
    private static let posterShade: CGFloat = 0.88
    /// Overhead key light (lux) and the image-based fill exponent.
    private static let keyIntensity: Float = 6000
    private static let fillExponent: Float = 0.0

    // Shelving dimensions (m), all measured from the bay's shelf face.
    private static let uprightThickness: Float = 0.035
    private static let shelfDepth: Float = 0.27
    private static let headerHeight: Float = 0.16
    private static let kickHeight: Float = 0.10

    // MARK: StoreRenderer

    public func build(blueprint: StoreBlueprint) {
        root.children.removeAll()
        boxes.removeAll()
        highlightedID = nil
        posterGeneration.removeAll()
        posterTextures.removeAll()
        staticEntities.removeAll()
        headerTops.removeAll()
        buildGeneration += 1
        root.addChild(lightProbe)

        var batches = Batches()
        let layout = blueprint.layout
        ceilingY = layout.roomBounds.max.y
        buildRoom(layout.roomBounds, &batches)
        let lamps = buildLamps(layout.roomBounds, &batches)
        addFloorShade(layout, lamps: lamps)
        buildBays(blueprint, &batches)
        buildFixtures(blueprint, &batches)
        buildSigns(blueprint, &batches)
        for slot in layout.slots {
            addBox(for: slot)
        }
        emit(batches)
        addKeyLight(layout.roomBounds)

        if surfaces.isReady {
            applySurfaces()
        } else {
            let generation = buildGeneration
            Task { @MainActor [weak self] in
                await StoreSurfaces.shared.prepare()
                guard let self, self.buildGeneration == generation else { return }
                self.applySurfaces()
            }
        }
    }

    public func setPoster(itemID: String, cgImage: CGImage) {
        guard boxes[itemID] != nil else { return }
        let stamp = (posterGeneration[itemID] ?? 0) + 1
        posterGeneration[itemID] = stamp
        Task { @MainActor [weak self] in
            guard let texture = try? await TextureResource(
                image: cgImage,
                options: .init(semantic: .color)
            ) else { return }  // keep whatever the box already shows
            guard let self, self.posterGeneration[itemID] == stamp,
                  let record = self.boxes[itemID] else { return }
            self.posterTextures[itemID] = texture
            record.face.model?.materials = [Self.posterMaterial(
                texture, highlighted: self.highlightedID == itemID)]
        }
    }

    public func setHighlight(itemID: String?) {
        guard itemID != highlightedID else { return }
        if let previous = highlightedID, let record = boxes[previous] {
            record.box.transform = record.baseTransform
            record.box.model?.materials = [Self.restingCase]
            record.face.model?.materials = [faceMaterial(for: previous, highlighted: false)]
        }
        highlightedID = itemID
        guard let itemID, let record = boxes[itemID] else { return }
        var transform = record.baseTransform
        transform.scale *= Self.highlightScale
        transform.translation += record.facing * Self.highlightLift
        record.box.transform = transform
        record.box.model?.materials = [Self.caseMaterial(highlighted: true)]
        record.face.model?.materials = [faceMaterial(for: itemID, highlighted: true)]
    }

    // MARK: Materials for per-entity pieces

    /// Black keep-case with a glossy shrink-wrap coat. Highlighted, the rim
    /// glows warm — with bloom it reads as the box lifting into a light.
    private static func caseMaterial(highlighted: Bool) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: StorePalette.caseBlack)
        material.roughness = 0.35
        material.clearcoat = 1.0
        material.clearcoatRoughness = 0.05
        if highlighted {
            material.emissiveColor = .init(color: StorePalette.highlight)
            material.emissiveIntensity = 2.2
        }
        return material
    }

    /// Cover art is the product, so it renders exactly as the poster file
    /// looks: unlit and outside the tone mapper, which otherwise greys and
    /// flattens it. The highlight lifts it from slightly-dimmed to full.
    private static func posterMaterial(
        _ texture: TextureResource, highlighted: Bool
    ) -> UnlitMaterial {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(
            tint: UIColor(white: highlighted ? 1.0 : posterShade, alpha: 1),
            texture: .init(texture))
        return material
    }

    private static func placeholderFace(highlighted: Bool) -> UnlitMaterial {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        let level: CGFloat = highlighted ? 0.32 : 0.22
        material.color = .init(tint: UIColor(red: level, green: level, blue: level * 1.15, alpha: 1))
        return material
    }

    private func faceMaterial(for itemID: String, highlighted: Bool) -> UnlitMaterial {
        if let texture = posterTextures[itemID] {
            return Self.posterMaterial(texture, highlighted: highlighted)
        }
        return Self.placeholderFace(highlighted: highlighted)
    }

    // MARK: Batching

    /// Static geometry accumulated per surface during a build.
    private struct Batches {
        private(set) var bySurface: [StoreSurface: StoreMeshBatch] = [:]
        private(set) var order: [StoreSurface] = []

        mutating func add(
            _ surface: StoreSurface, min lo: SIMD3<Float>, max hi: SIMD3<Float>,
            bevel: Float = 0
        ) {
            if bySurface[surface] == nil {
                bySurface[surface] = StoreMeshBatch(surface: surface)
                order.append(surface)
            }
            bySurface[surface]?.add(min: lo, max: hi, bevel: bevel)
        }
    }

    /// Mesh generation for the merged static geometry is the one heavy
    /// step left in a build (~0.6 s on the simulator), so it runs off the
    /// main actor. The root stays hidden until every static mesh is
    /// attached: the store appears whole, never as boxes floating in a void.
    private func emit(_ batches: Batches) {
        var pending: [(entity: ModelEntity, descriptor: MeshDescriptor)] = []
        for (index, surface) in batches.order.enumerated() {
            guard let descriptor = batches.bySurface[surface]?.descriptor(name: "static-\(index)")
            else { continue }
            let entity = ModelEntity()
            entity.name = "static-\(index)"
            if !Self.castsShadow(surface) {
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            }
            receiveLight(entity)
            root.addChild(entity)
            staticEntities.append((entity, surface))
            pending.append((entity, descriptor))
        }
        root.isEnabled = false
        let generation = buildGeneration
        Task { @MainActor [weak self] in
            var meshes: [MeshResource?] = []
            for item in pending {
                meshes.append(try? await MeshResource(from: [item.descriptor]))
            }
            guard let self, self.buildGeneration == generation else { return }
            for (item, mesh) in zip(pending, meshes) {
                guard let mesh,
                      let surface = self.staticEntities.first(where: { $0.entity === item.entity })?.surface
                else { continue }
                item.entity.model = ModelComponent(
                    mesh: mesh, materials: [self.surfaces.material(for: surface)])
            }
            self.root.isEnabled = true
        }
    }

    /// The room shell and light sources never cast: the ceiling sits
    /// between the key light and the floor, and a lamp shadowing its own
    /// light would black the store out.
    private static func castsShadow(_ surface: StoreSurface) -> Bool {
        switch surface {
        case .carpet, .wall, .ceiling, .lamp, .lampFrame, .headerLight, .accent: return false
        default: return true
        }
    }

    private func receiveLight(_ entity: Entity) {
        entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: lightProbe))
    }

    /// Swaps the flat-color stand-ins for textured materials and switches
    /// on the image-based light, once StoreSurfaces has drawn everything.
    private func applySurfaces() {
        for (entity, surface) in staticEntities where entity.model != nil {
            entity.model?.materials = [surfaces.material(for: surface)]
        }
        if let environment = surfaces.environment {
            lightProbe.components.set(ImageBasedLightComponent(
                source: .single(environment), intensityExponent: Self.fillExponent))
        }
    }

    // MARK: Lighting

    /// One overhead key, angled a little so shelves throw their shadow into
    /// the aisle rather than straight down under themselves. Shadows reach
    /// about one aisle from the camera; past that the baked contact shadows
    /// carry the grounding.
    private func addKeyLight(_ bounds: StoreBox3) {
        let key = Entity()
        key.components.set(DirectionalLightComponent(
            color: UIColor(red: 1.0, green: 0.95, blue: 0.86, alpha: 1),
            intensity: Self.keyIntensity))
        key.components.set(DirectionalLightComponent.Shadow(
            shadowProjection: .automatic(maximumDistance: 9), depthBias: 2))
        let center = bounds.center
        key.look(
            at: SIMD3(center.x, 0, center.z),
            from: SIMD3(center.x - 3.5, 5, center.z - 2.5),
            relativeTo: nil)
        root.addChild(key)
    }

    // MARK: Room

    private func buildRoom(_ bounds: StoreBox3, _ batches: inout Batches) {
        let lo = bounds.min, hi = bounds.max
        let t = Self.wallThickness
        batches.add(.carpet, min: SIMD3(lo.x - t, lo.y - 0.05, lo.z - t), max: SIMD3(hi.x + t, lo.y, hi.z + t))
        batches.add(.ceiling, min: SIMD3(lo.x - t, hi.y, lo.z - t), max: SIMD3(hi.x + t, hi.y + 0.05, hi.z + t))
        // Walls straddle the boundary planes: the walker's collision math
        // clamps to roomBounds, so thickness never eats aisle space.
        batches.add(.wall, min: SIMD3(lo.x, lo.y, lo.z - t / 2), max: SIMD3(hi.x, hi.y, lo.z + t / 2))
        batches.add(.wall, min: SIMD3(lo.x, lo.y, hi.z - t / 2), max: SIMD3(hi.x, hi.y, hi.z + t / 2))
        batches.add(.wall, min: SIMD3(lo.x - t / 2, lo.y, lo.z), max: SIMD3(lo.x + t / 2, hi.y, hi.z))
        batches.add(.wall, min: SIMD3(hi.x - t / 2, lo.y, lo.z), max: SIMD3(hi.x + t / 2, hi.y, hi.z))
    }

    /// Recessed 60 × 120 cm fluorescent troffers on a regular grid, each a
    /// bright diffuser in a slim metal frame.
    @discardableResult
    private func buildLamps(_ bounds: StoreBox3, _ batches: inout Batches) -> [SIMD2<Float>] {
        var centers: [SIMD2<Float>] = []
        let size = bounds.size
        let spacing = SIMD2<Float>(3.0, 2.4)
        let columns = max(1, Int((size.x / spacing.x).rounded()))
        let rows = max(1, Int((size.z / spacing.y).rounded()))
        let stepX = size.x / Float(columns), stepZ = size.z / Float(rows)
        let y = bounds.max.y
        for c in 0..<columns {
            for r in 0..<rows {
                let x = bounds.min.x + stepX * (Float(c) + 0.5)
                let z = bounds.min.z + stepZ * (Float(r) + 0.5)
                batches.add(.lampFrame,
                            min: SIMD3(x - 0.64, y - 0.012, z - 0.34),
                            max: SIMD3(x + 0.64, y, z + 0.34))
                batches.add(.lamp,
                            min: SIMD3(x - 0.58, y - 0.018, z - 0.28),
                            max: SIMD3(x + 0.58, y - 0.008, z + 0.28),
                            bevel: 0.004)
                centers.append(SIMD2(x, z))
            }
        }
        return centers
    }

    /// Baked floor lighting: one transparent shade layer over the carpet
    /// that pools light under each troffer and darkens toward every
    /// fixture's footprint — the soft falloff and contact occlusion a
    /// realtime light rig can't afford across a whole store. Drawn at a
    /// few texels per meter; the blur IS the look.
    private func addFloorShade(_ layout: StoreLayout, lamps: [SIMD2<Float>]) {
        let bounds = layout.roomBounds
        let size = bounds.size
        let texelsPerMeter: Float = 10
        let w = max(4, Int(size.x * texelsPerMeter)), h = max(4, Int(size.z * texelsPerMeter))
        let footprints = layout.colliders.map {
            (SIMD2($0.min.x, $0.min.z), SIMD2($0.max.x, $0.max.z))
        }
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for j in 0..<h {
            for i in 0..<w {
                let p = SIMD2(
                    bounds.min.x + (Float(i) + 0.5) / texelsPerMeter,
                    bounds.min.z + (Float(j) + 0.5) / texelsPerMeter)
                // Nearest troffer's falloff, so pools read between lamps.
                var light: Float = 0
                for lamp in lamps {
                    light = max(light, exp(-simd_length_squared(p - lamp) / 1.6))
                }
                var nearest = Float.greatestFiniteMagnitude
                for (lo, hi) in footprints {
                    let dx = max(lo.x - p.x, 0, p.x - hi.x)
                    let dz = max(lo.y - p.y, 0, p.y - hi.y)
                    nearest = min(nearest, (dx * dx + dz * dz).squareRoot())
                }
                // Distance to the nearest wall counts as occlusion too.
                let wall = min(p.x - bounds.min.x, bounds.max.x - p.x,
                               p.y - bounds.min.z, bounds.max.z - p.y)
                let ao = 1 - 0.55 * exp(-nearest / 0.30) - 0.30 * exp(-wall / 0.45)
                let lit = (0.58 + 0.42 * light) * ao
                // Black, carried entirely in alpha (premultiplied: RGB 0).
                let shade = UInt8(max(0, min(0.75, 1 - lit)) * 255)
                let index = (j * w + i) * 4
                bytes[index] = 0
                bytes[index + 1] = 0
                bytes[index + 2] = 0
                bytes[index + 3] = shade
            }
        }
        guard let image = StoreTextureArt.image(
            bytes: bytes, width: w, height: h, alpha: true) else { return }

        let plane = ModelEntity(
            mesh: .generatePlane(width: size.x, depth: size.z),
            materials: [])
        plane.isEnabled = false
        plane.name = "floor-shade"
        // A centimeter up: any closer and the transparent pass loses the
        // depth test to the carpet at distance.
        plane.position = SIMD3(bounds.center.x, bounds.min.y + 0.01, bounds.center.z)
        plane.components.set(DynamicLightShadowComponent(castsShadow: false))
        root.addChild(plane)
        let generation = buildGeneration
        Task { @MainActor [weak self] in
            let texture: TextureResource
            do {
                texture = try await TextureResource(image: image, options: .init(semantic: .color))
            } catch {
                return
            }
            guard let self, self.buildGeneration == generation else { return }
            var material = UnlitMaterial(applyPostProcessToneMap: false)
            material.color = .init(tint: .white, texture: .init(texture))
            material.blending = .transparent(opacity: 1.0)
            plane.model?.materials = [material]
            plane.isEnabled = true
        }
    }

    // MARK: Bays & shelves

    /// A bay's local frame: its shelf face, the axis along the run, and
    /// how big it is along each.
    private struct BayFrame {
        let box: StoreBox3
        let facing: SIMD3<Float>
        let lateral: SIMD3<Float>
        let width: Float
        let depth: Float
        let height: Float
        let faceCenter: SIMD3<Float>

        init(box: StoreBox3, facing: SIMD3<Float>) {
            self.box = box
            self.facing = facing
            lateral = abs(facing.x) > abs(facing.z) ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)
            width = abs(simd_dot(box.size, lateral))
            depth = abs(simd_dot(box.size, facing))
            height = box.size.y
            var center = box.center + facing * (depth / 2)
            center.y = box.min.y
            faceCenter = center
        }

        /// An axis-aligned piece given in bay coordinates: `lat` along the
        /// run (0 = bay center), `out` from the shelf face into the aisle
        /// (negative = into the unit), `y` above the bay's base.
        func piece(
            lat: ClosedRange<Float>, out: ClosedRange<Float>, y: ClosedRange<Float>
        ) -> (SIMD3<Float>, SIMD3<Float>) {
            let a = faceCenter + lateral * lat.lowerBound + facing * out.lowerBound
                + SIMD3(0, y.lowerBound, 0)
            let b = faceCenter + lateral * lat.upperBound + facing * out.upperBound
                + SIMD3(0, y.upperBound, 0)
            return (simd_min(a, b), simd_max(a, b))
        }
    }

    /// Bays render as fitted shelving units rather than solid blocks:
    /// maple uprights and header, a dark slatwall back, a kick base, and a
    /// lipped shelf under each row of boxes (heights
    /// recovered from the slots that rest against the bay — the blueprint
    /// doesn't say "shelf", the geometry does). When a section's shelves
    /// start high, the space below becomes a closed cabinet instead of bare
    /// back panel. Fixture colliders (checkout, cart) are dressed in
    /// buildFixtures.
    private func buildBays(_ blueprint: StoreBlueprint, _ batches: inout Batches) {
        let layout = blueprint.layout
        let fixtureIndices = Set(blueprint.fixtures.compactMap(\.colliderIndex))
        var sectionOfBay: [Int: StoreSection] = [:]
        for placed in blueprint.sections {
            for index in placed.bayIndices { sectionOfBay[index] = placed.section }
        }
        // Slots grouped by the bay they rest against.
        var slotsByBay: [Int: [BoxSlot]] = [:]
        for slot in layout.slots {
            let c = slot.frame.center
            for (index, bay) in layout.colliders.enumerated() where !fixtureIndices.contains(index) {
                let expanded = StoreBox3(
                    min: bay.min - SIMD3(repeating: 0.15),
                    max: bay.max + SIMD3(repeating: 0.15))
                if expanded.contains(c) {
                    slotsByBay[index, default: []].append(slot)
                    break
                }
            }
        }

        for (index, bay) in layout.colliders.enumerated() {
            guard !fixtureIndices.contains(index) else { continue }
            let resting = slotsByBay[index] ?? []
            let facing = resting.first?.facing
                ?? Self.inferredFacing(of: bay, index: index, layout: layout)
            let frame = BayFrame(box: bay, facing: facing)
            var shelves: [Float] = []
            for slot in resting {
                let y = (slot.frame.min.y * 100).rounded() / 100 - bay.min.y
                if !shelves.contains(y) { shelves.append(y) }
            }
            if shelves.isEmpty { shelves = [0.5, 1.1, 1.7] }
            shelves.sort()
            let contentTop = resting.map { $0.frame.max.y - bay.min.y }.max() ?? 0
            headerTops[index] = bay.min.y + addShelvingUnit(
                frame, shelves: shelves, contentTop: contentTop,
                section: sectionOfBay[index], &batches)
        }
    }

    /// Facing for a bay with nothing on it: away from the wall it backs
    /// onto, else away from its back-to-back gondola partner.
    private static func inferredFacing(of bay: StoreBox3, index: Int, layout: StoreLayout) -> SIMD3<Float> {
        let room = layout.roomBounds
        let eps: Float = 0.05
        if abs(bay.min.x - room.min.x) < eps { return SIMD3(1, 0, 0) }
        if abs(bay.max.x - room.max.x) < eps { return SIMD3(-1, 0, 0) }
        if abs(bay.min.z - room.min.z) < eps { return SIMD3(0, 0, 1) }
        if abs(bay.max.z - room.max.z) < eps { return SIMD3(0, 0, -1) }
        for (other, partner) in layout.colliders.enumerated() where other != index {
            let overlapsX = partner.min.x < bay.max.x && partner.max.x > bay.min.x
            if overlapsX && abs(partner.min.z - bay.max.z) < eps { return SIMD3(0, 0, -1) }
            if overlapsX && abs(partner.max.z - bay.min.z) < eps { return SIMD3(0, 0, 1) }
        }
        return SIMD3(0, 0, 1)
    }

    /// Builds one unit and returns the height of its top (the header can
    /// rise above the collider when a dense rung's top row reaches it —
    /// colliders are 2D, so only the eye cares).
    @discardableResult
    private func addShelvingUnit(
        _ f: BayFrame, shelves: [Float], contentTop: Float, section: StoreSection?,
        _ batches: inout Batches
    ) -> Float {
        let half = f.width / 2
        let u = Self.uprightThickness
        let h = max(f.height, contentTop + 0.03 + Self.headerHeight)
        let back = -f.depth
        let shelf = Self.shelfDepth

        func add(_ surface: StoreSurface, lat: ClosedRange<Float>, out: ClosedRange<Float>,
                 y: ClosedRange<Float>, bevel: Float = 0) {
            let (lo, hi) = f.piece(lat: lat, out: out, y: y)
            batches.add(surface, min: lo, max: hi, bevel: bevel)
        }

        // Carcass.
        add(.slatwall, lat: -(half - u)...(half - u), out: back...0,
            y: Self.kickHeight...(h - Self.headerHeight))
        add(.woodUpright, lat: -half...(-half + u), out: back...(shelf + 0.02), y: 0...h, bevel: 0.008)
        add(.woodUpright, lat: (half - u)...half, out: back...(shelf + 0.02), y: 0...h, bevel: 0.008)
        add(.charcoal, lat: -(half - u)...(half - u), out: back...(shelf - 0.05),
            y: 0...Self.kickHeight, bevel: 0.004)
        add(.wood, lat: -half...half, out: back...(shelf + 0.03),
            y: (h - Self.headerHeight)...h, bevel: 0.01)
        // Section-colored light line along the header's face: wayfinding
        // down the whole run, not just under the one hanging sign.
        add(section.map(StoreSurface.accent) ?? .headerLight,
            lat: -(half - 0.06)...(half - 0.06), out: (shelf + 0.03)...(shelf + 0.036),
            y: (h - 0.105)...(h - 0.055))

        // Shelves: board and ticket-rail lip.
        for y in shelves {
            // The board stops behind the lip; coplanar fronts z-fight.
            add(.wood, lat: -(half - u)...(half - u), out: -0.01...(shelf - 0.012),
                y: (y - 0.022)...y, bevel: 0.005)
            add(.charcoal, lat: -(half - u)...(half - u), out: (shelf - 0.012)...shelf,
                y: (y - 0.022)...(y + 0.028), bevel: 0.003)
        }
        if let lowest = shelves.first, lowest >= 0.55 {
            add(.wood, lat: -(half - u)...(half - u), out: 0...(shelf - 0.012),
                y: Self.kickHeight...(lowest - 0.022), bevel: 0.006)
        }
        return h
    }

    // MARK: Section signs

    private func buildSigns(_ blueprint: StoreBlueprint, _ batches: inout Batches) {
        let ceilingY = blueprint.layout.roomBounds.max.y
        for placed in blueprint.sections {
            guard let firstBay = placed.bayIndices.first,
                  blueprint.layout.colliders.indices.contains(firstBay) else { continue }
            let bay = blueprint.layout.colliders[firstBay]
            // Sign normal: horizontal direction from the bay center out to
            // the sign anchor (the solver hangs it proud of the bay face).
            var normal = placed.signPosition - bay.center
            normal.y = 0
            let length = simd_length(normal)
            normal = length > 0.001 ? normal / length : SIMD3(0, 0, 1)
            let snapped = abs(normal.x) > abs(normal.z)
                ? SIMD3<Float>(normal.x > 0 ? 1 : -1, 0, 0)
                : SIMD3<Float>(0, 0, normal.z > 0 ? 1 : -1)

            let height: Float = 0.36
            let center = SIMD3(
                placed.signPosition.x,
                max(placed.signPosition.y, headerTops[firstBay] ?? bay.max.y) + 0.08 + height / 2,
                placed.signPosition.z)
            // The New Releases wall gets the starred marquee treatment.
            let text = placed.section == .newReleases
                ? "★ \(placed.section.displayName) ★"
                : placed.section.displayName
            addLightbox(
                name: "sign-\(placed.section.rawValue)", text: text,
                color: StorePalette.signColor(for: placed.section),
                center: center, facing: snapped, width: 1.6, height: height,
                hangTo: ceilingY, &batches)
        }
    }

    /// An internally lit sign: a charcoal casing, an emissive printed face,
    /// and (optionally) two drop rods to the ceiling.
    private func addLightbox(
        name: String, text: String, color: UIColor,
        center: SIMD3<Float>, facing: SIMD3<Float>, width: Float, height: Float,
        hangTo ceilingY: Float?, _ batches: inout Batches
    ) {
        let lateral: SIMD3<Float> = abs(facing.x) > abs(facing.z) ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)
        let depth: Float = 0.07
        let halfExtent = lateral * (width / 2) + abs(facing) * (depth / 2) + SIMD3(0, height / 2, 0)
        batches.add(.charcoal, min: center - halfExtent, max: center + halfExtent, bevel: 0.012)
        if let ceilingY {
            for side: Float in [-1, 1] {
                let rod = center + lateral * side * (width / 2 - 0.18)
                batches.add(.darkMetal,
                            min: SIMD3(rod.x - 0.006, center.y + height / 2, rod.z - 0.006),
                            max: SIMD3(rod.x + 0.006, ceilingY, rod.z + 0.006))
            }
        }

        let face = ModelEntity(
            mesh: .generatePlane(width: width - 0.06, height: height - 0.06, cornerRadius: 0.02),
            materials: [Self.signMaterial(color: color, texture: nil)])
        face.name = name
        Self.orient(face, to: facing)
        face.position = center + facing * (depth / 2 + 0.002)
        face.components.set(DynamicLightShadowComponent(castsShadow: false))
        receiveLight(face)
        root.addChild(face)

        let generation = buildGeneration
        let aspect = CGFloat(width / height)
        let image = Self.signTexture(text: text, color: color, aspect: aspect)
        Task { @MainActor [weak self] in
            guard let image, let texture = try? await TextureResource(
                image: image, options: .init(semantic: .color)) else { return }
            guard let self, self.buildGeneration == generation else { return }
            face.model?.materials = [Self.signMaterial(color: color, texture: texture)]
        }
    }

    /// Light passes through the printed face: the face IS the light, so it
    /// is unlit and shown exactly as printed; its white type is bright
    /// enough to bloom.
    private static func signMaterial(color: UIColor, texture: TextureResource?) -> UnlitMaterial {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        if let texture {
            material.color = .init(tint: .white, texture: .init(texture))
        } else {
            material.color = .init(tint: color)
        }
        return material
    }

    /// The printed sign face: a lit gradient in the section color, heavy
    /// rounded type, and a fine inset keyline.
    private static func signTexture(text: String, color: UIColor, aspect: CGFloat) -> CGImage? {
        let width: CGFloat = 1024
        let height = (width / aspect).rounded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { context in
            let ctx = context.cgContext
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            let top = UIColor(hue: hue, saturation: saturation * 0.85, brightness: min(1, brightness * 1.1), alpha: 1)
            let bottom = UIColor(hue: hue, saturation: min(1, saturation * 1.05), brightness: brightness * 0.62, alpha: 1)
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(4)
            ctx.addPath(UIBezierPath(roundedRect: rect.insetBy(dx: 18, dy: 18), cornerRadius: 14).cgPath)
            ctx.strokePath()

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            var fontSize = height * 0.52
            var rendered: NSAttributedString
            repeat {
                var font = UIFont.systemFont(ofSize: fontSize, weight: .heavy)
                if let rounded = font.fontDescriptor.withDesign(.rounded) {
                    font = UIFont(descriptor: rounded, size: fontSize)
                }
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.35)
                shadow.shadowOffset = CGSize(width: 0, height: 3)
                shadow.shadowBlurRadius = 6
                rendered = NSAttributedString(string: text.uppercased(), attributes: [
                    .font: font,
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: paragraph,
                    .kern: fontSize * 0.04,
                    .shadow: shadow,
                ])
                fontSize -= 4
            } while rendered.size().width > width - 110 && fontSize > 24
            let size = rendered.size()
            rendered.draw(in: CGRect(
                x: (width - size.width) / 2, y: (height - size.height) / 2,
                width: size.width, height: size.height))
        }.cgImage
    }

    // MARK: Storefront fixtures

    /// Turns a +Z-authored entity (planes, offset children) to face `facing`.
    private static func orient(_ entity: Entity, to facing: SIMD3<Float>) {
        if simd_dot(facing, SIMD3(0, 0, 1)) < -0.999 {
            entity.orientation = simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0))
        } else {
            entity.orientation = simd_quatf(from: SIMD3(0, 0, 1), to: facing)
        }
    }

    private func buildFixtures(_ blueprint: StoreBlueprint, _ batches: inout Batches) {
        for fixture in blueprint.fixtures {
            switch fixture.kind {
            case .doorway: buildDoorway(fixture, &batches)
            case .checkoutCounter: buildCheckout(fixture, &batches)
            case .returnsCart: buildCart(fixture, &batches)
            }
        }
    }

    /// Centered-size helper for fixture pieces.
    private static func box(
        _ surface: StoreSurface, _ size: SIMD3<Float>, at center: SIMD3<Float>,
        bevel: Float = 0, into batches: inout Batches
    ) {
        batches.add(surface, min: center - size / 2, max: center + size / 2, bevel: bevel)
    }

    /// Glass double door in a dark aluminium storefront frame, push bars,
    /// an entry mat, and the obligatory "BE KIND · REWIND" lightbox over the
    /// opening. The wall stays solid (the box is a marker, not a hole); the
    /// glass looks out on a lit night street.
    private func buildDoorway(_ fixture: PlacedFixture, _ batches: inout Batches) {
        let box = fixture.box
        let center = box.center
        let width = box.size.x
        let height = box.size.y
        let wallZ = box.max.z
        let proud = wallZ - Self.wallThickness / 2 - 0.03

        // The street beyond, then the glass in front of it.
        let night = ModelEntity(
            mesh: .generatePlane(width: width - 0.12, height: height - 0.08),
            materials: [nightMaterial()])
        night.name = "night"
        Self.orient(night, to: SIMD3(0, 0, -1))
        night.position = SIMD3(center.x, (height - 0.08) / 2, wallZ - Self.wallThickness / 2 - 0.004)
        night.components.set(DynamicLightShadowComponent(castsShadow: false))
        root.addChild(night)

        var glassMaterial = PhysicallyBasedMaterial()
        glassMaterial.baseColor = .init(tint: UIColor(red: 0.05, green: 0.07, blue: 0.10, alpha: 1))
        glassMaterial.roughness = 0.04
        glassMaterial.clearcoat = 1.0
        glassMaterial.clearcoatRoughness = 0.02
        glassMaterial.blending = .transparent(opacity: 0.28)
        let glass = ModelEntity(
            mesh: .generateBox(size: SIMD3(width - 0.12, height - 0.08, 0.012)),
            materials: [glassMaterial])
        glass.position = SIMD3(center.x, (height - 0.08) / 2, proud)
        glass.components.set(DynamicLightShadowComponent(castsShadow: false))
        receiveLight(glass)
        root.addChild(glass)

        // Frame: jambs, header, center mullion between the two leaves.
        Self.box(.darkMetal, SIMD3(0.08, height, 0.10), at: SIMD3(box.min.x + 0.04, height / 2, proud), bevel: 0.01, into: &batches)
        Self.box(.darkMetal, SIMD3(0.08, height, 0.10), at: SIMD3(box.max.x - 0.04, height / 2, proud), bevel: 0.01, into: &batches)
        Self.box(.darkMetal, SIMD3(width, 0.10, 0.10), at: SIMD3(center.x, height - 0.05, proud), bevel: 0.01, into: &batches)
        Self.box(.darkMetal, SIMD3(0.06, height - 0.08, 0.10), at: SIMD3(center.x, (height - 0.08) / 2, proud), bevel: 0.01, into: &batches)
        // Push bars across both leaves.
        let leaf = (width - 0.21) / 2
        Self.box(.metal, SIMD3(leaf - 0.14, 0.04, 0.05), at: SIMD3(center.x - leaf / 2 - 0.02, 0.98, proud - 0.07), bevel: 0.015, into: &batches)
        Self.box(.metal, SIMD3(leaf - 0.14, 0.04, 0.05), at: SIMD3(center.x + leaf / 2 + 0.02, 0.98, proud - 0.07), bevel: 0.015, into: &batches)
        // Entry mat.
        Self.box(.charcoal, SIMD3(width - 0.1, 0.012, 1.0), at: SIMD3(center.x, 0.006, wallZ - 0.6), bevel: 0.004, into: &batches)

        addLightbox(
            name: "sign-rewind", text: "Be Kind · Rewind", color: StorePalette.maroon,
            center: SIMD3(center.x, height + 0.32, proud - 0.04), facing: SIMD3(0, 0, -1),
            width: 1.6, height: 0.36, hangTo: nil, &batches)
    }

    private func nightMaterial() -> any RealityKit.Material {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: UIColor(red: 0.03, green: 0.05, blue: 0.12, alpha: 1))
        if let texture = surfaces.nightGlass {
            material.color = .init(tint: .white, texture: .init(texture))
        } else {
            let generation = buildGeneration
            Task { @MainActor [weak self] in
                await StoreSurfaces.shared.prepare()
                guard let self, self.buildGeneration == generation,
                      let texture = self.surfaces.nightGlass else { return }
                for case let entity as ModelEntity in self.root.children where entity.name == "night" {
                    var lit = UnlitMaterial(applyPostProcessToneMap: false)
                    lit.color = .init(tint: .white, texture: .init(texture))
                    entity.model?.materials = [lit]
                }
            }
        }
        return material
    }

    /// Teal laminate counter with a maple top, a register with a glowing
    /// green screen, and a hanging Checkout lightbox. Its collider is
    /// skipped by buildBays.
    private func buildCheckout(_ fixture: PlacedFixture, _ batches: inout Batches) {
        let box = fixture.box
        let center = box.center
        let size = box.size
        let facing = fixture.facing
        let frontZ = center.z + facing.z * (size.z / 2)

        Self.box(.laminate, SIMD3(size.x, size.y - 0.16, size.z - 0.06),
                 at: SIMD3(center.x, 0.10 + (size.y - 0.16) / 2, center.z), bevel: 0.012, into: &batches)
        Self.box(.wood, SIMD3(size.x + 0.10, 0.06, size.z + 0.12),
                 at: SIMD3(center.x, size.y - 0.03, center.z), bevel: 0.012, into: &batches)
        Self.box(.charcoal, SIMD3(size.x - 0.04, 0.10, size.z - 0.12),
                 at: SIMD3(center.x, 0.05, center.z), bevel: 0.004, into: &batches)
        // A maple band across the counter front.
        Self.box(.wood, SIMD3(size.x - 0.06, 0.05, 0.012),
                 at: SIMD3(center.x, size.y * 0.62, frontZ + facing.z * 0.006), into: &batches)
        // Register on the top, off-center toward the aisle side.
        let registerX = center.x - size.x / 4
        Self.box(.charcoal, SIMD3(0.36, 0.10, 0.32), at: SIMD3(registerX, size.y + 0.05, center.z), bevel: 0.015, into: &batches)
        Self.box(.charcoal, SIMD3(0.30, 0.20, 0.06), at: SIMD3(registerX, size.y + 0.20, center.z - facing.z * 0.08), bevel: 0.012, into: &batches)
        var screenMaterial = PhysicallyBasedMaterial()
        screenMaterial.baseColor = .init(tint: .black)
        screenMaterial.emissiveColor = .init(color: UIColor(red: 0.30, green: 0.85, blue: 0.48, alpha: 1))
        screenMaterial.emissiveIntensity = 0.9
        screenMaterial.roughness = 0.1
        let screen = ModelEntity(
            mesh: .generatePlane(width: 0.24, height: 0.14, cornerRadius: 0.01),
            materials: [screenMaterial])
        Self.orient(screen, to: facing)
        screen.position = SIMD3(registerX, size.y + 0.20, center.z - facing.z * 0.08 + facing.z * 0.031)
        root.addChild(screen)

        addLightbox(
            name: "sign-checkout", text: "Checkout", color: StorePalette.teal,
            center: SIMD3(center.x, 2.35, frontZ + facing.z * 0.15), facing: facing,
            width: 1.4, height: 0.34, hangTo: ceilingY, &batches)
    }

    /// Wheeled chrome returns cart. The section sign ("Returns") hangs when
    /// the cart has stock; the plaque on the cart face is permanent.
    private func buildCart(_ fixture: PlacedFixture, _ batches: inout Batches) {
        let box = fixture.box
        let center = box.center
        let size = box.size
        let facing = fixture.facing

        for dx in [-1, 1] as [Float] {
            for dz in [-1, 1] as [Float] {
                Self.box(.metal, SIMD3(0.04, size.y - 0.08, 0.04),
                         at: SIMD3(center.x + dx * (size.x / 2 - 0.03), 0.08 + (size.y - 0.08) / 2,
                                   center.z + dz * (size.z / 2 - 0.03)),
                         bevel: 0.015, into: &batches)
                Self.box(.charcoal, SIMD3(0.06, 0.07, 0.06),
                         at: SIMD3(center.x + dx * (size.x / 2 - 0.06), 0.035,
                                   center.z + dz * (size.z / 2 - 0.06)),
                         bevel: 0.02, into: &batches)
            }
        }
        // Bin shelves under the two slot rows, plus a bottom tray.
        for y in [0.10, 0.30, 0.70] as [Float] {
            Self.box(.metal, SIMD3(size.x - 0.04, 0.02, size.z - 0.04),
                     at: SIMD3(center.x, y, center.z), bevel: 0.006, into: &batches)
        }
        for dz in [-1, 1] as [Float] {
            Self.box(.metal, SIMD3(size.x, 0.03, 0.03),
                     at: SIMD3(center.x, size.y - 0.015, center.z + dz * (size.z / 2 - 0.02)),
                     bevel: 0.012, into: &batches)
        }

        // Permanent plaque on the front rim.
        let plaqueCenter = SIMD3(center.x, size.y - 0.14, center.z + facing.z * (size.z / 2 + 0.02))
        addLightbox(
            name: "sign-returns-plaque", text: "Returns",
            color: StorePalette.signColor(for: .returns),
            center: plaqueCenter, facing: facing, width: 0.7, height: 0.18, hangTo: nil, &batches)
    }

    // MARK: Movie boxes

    private func caseMesh(_ size: SIMD3<Float>) -> MeshResource {
        let key = SIMD3<Int32>(size * 1000, rounding: .toNearestOrEven)
        if let mesh = caseMeshes[key] { return mesh }
        let mesh = MeshResource.generateBox(size: size, cornerRadius: 0.006)
        caseMeshes[key] = mesh
        return mesh
    }

    private func faceMesh(width: Float, height: Float) -> MeshResource {
        let key = SIMD2<Int32>(Int32((width * 1000).rounded()), Int32((height * 1000).rounded()))
        if let mesh = faceMeshes[key] { return mesh }
        let mesh = MeshResource.generatePlane(width: width, height: height, cornerRadius: 0.004)
        faceMeshes[key] = mesh
        return mesh
    }

    private func addBox(for slot: BoxSlot) {
        let size = slot.frame.size
        let box = ModelEntity(mesh: caseMesh(size), materials: [Self.restingCase])
        box.position = slot.frame.center
        box.name = slot.itemID
        receiveLight(box)

        // The cover sits under the case's clear sleeve, inset from the rim
        // so a sliver of black case frames it — the detail that reads as a
        // real keep-case rather than a texture on a block.
        let faceWidth = abs(slot.facing.x) > abs(slot.facing.z) ? size.z : size.x
        let halfDepth = abs(simd_dot(size, slot.facing)) * 0.5
        let face = ModelEntity(
            mesh: faceMesh(width: faceWidth - 0.012, height: size.y - 0.012),
            materials: [Self.restingPlaceholder])
        face.name = slot.itemID + "/face"
        Self.orient(face, to: slot.facing)
        face.position = slot.facing * (halfDepth + 0.0015)
        face.components.set(DynamicLightShadowComponent(castsShadow: false))
        receiveLight(face)
        box.addChild(face)

        root.addChild(box)
        boxes[slot.itemID] = BoxRecord(
            box: box,
            face: face,
            facing: slot.facing,
            baseTransform: box.transform
        )
    }
}

#endif
