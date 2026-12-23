import CoreGraphics
import Foundation

// MARK: - Renderer seam
// The one boundary the 3D engine is allowed to occupy. Everything upstream
// (layout, walking, picking, texture planning) is pure Core math; the renderer
// only ever draws a StoreLayout, swaps poster textures, and moves a highlight.
// The protocol exists for the RecordingStoreRenderer test double — NOT for a
// second backend — so it stays associatedtype-free and deliberately tiny:
// three calls is the entire engine API surface, which is what keeps
// engine-API risk near zero.
//
// Intentionally NOT @available-gated: the test double must instantiate on any
// OS the test bundle runs on. Only the RealityKit-backed conformance
// (StoreSceneBuilder) carries the iOS 26 / tvOS 26 gate.

/// What the store scene needs from a rendering engine. All calls arrive on
/// the main actor because RealityKit entity mutation is main-thread-bound and
/// the test double wants deterministic call ordering.
@MainActor
public protocol StoreRenderer: AnyObject {

    /// (Re)builds the whole scene from a blueprint (layout + sections for
    /// signage). Idempotent: a second call discards the previous scene
    /// graph, so callers never diff.
    func build(blueprint: StoreBlueprint)

    /// Swaps the cover art on one box. Called at least twice per box —
    /// blurhash placeholder first, real poster later — through the same path,
    /// so implementations must tolerate replacement at any time.
    func setPoster(itemID: String, cgImage: CGImage)

    /// Moves the gaze highlight to `itemID`, restoring whichever box held it
    /// before. `nil` clears the highlight entirely.
    func setHighlight(itemID: String?)
}
