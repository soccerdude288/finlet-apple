import Foundation

#if canImport(RealityKit)
import Metal
import MetalPerformanceShaders
import RealityKit
import SwiftUI

// MARK: - Store post-processing
// Screen-space finishing for the rental store's RealityView: the one place
// the camera image is touched after RealityKit renders it. StoreSceneView
// calls `configure(_:)` once from its make closure.

@available(iOS 26.0, tvOS 26.0, *)
enum StorePostProcess {
    // A high threshold favors emissive fixtures over poster art. Intensity keeps
    // the glow restrained, and radius is measured in quarter-resolution pixels.
    static let threshold: Float = 0.8
    static let intensity: Float = 1.8
    static let radius: Float = 12.0

    @MainActor
    static func configure(_ content: inout RealityViewCameraContent) {
        content.renderingEffects.customPostProcessing = .effect(StoreFinishEffect())
    }
}

@available(iOS 26.0, tvOS 26.0, *)
private struct StoreFinishEffect: PostProcessEffect {
    private let resources = StoreFinishResources()

    mutating func prepare(for device: any MTLDevice) {
        resources.prepare(device: device)
    }

    mutating func postProcess(context: borrowing PostProcessEffectContext<any MTLCommandBuffer>) {
        let source = context.sourceColorTexture
        let target = context.targetColorTexture
        let commandBuffer = context.commandBuffer
        guard resources.encode(source: source, target: target,
                               commandBuffer: commandBuffer, device: context.device) else {
            // RealityKit still needs a target write when this device or texture
            // cannot support the finishing kernels.
            guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: min(source.width, target.width),
                                          height: min(source.height, target.height), depth: 1),
                      to: target, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
            return
        }
    }
}

@available(iOS 26.0, tvOS 26.0, *)
private final class StoreFinishResources: @unchecked Sendable {
    private struct Slot {
        let bright: any MTLTexture
        let blurred: any MTLTexture
        var busy: Bool
    }

    private let lock = NSLock()
    private var deviceID: ObjectIdentifier?
    private var brightPipeline: (any MTLComputePipelineState)?
    private var compositePipeline: (any MTLComputePipelineState)?
    private var blur: MPSImageGaussianBlur?
    private var slots: [Slot] = []
    private var slotWidth = 0
    private var slotHeight = 0

    func prepare(device: any MTLDevice) {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(device)
        guard deviceID != id else { return }
        deviceID = id
        slots.removeAll()
        slotWidth = 0
        slotHeight = 0
        brightPipeline = nil
        compositePipeline = nil
        blur = nil
        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let bright = library.makeFunction(name: "storeBright"),
              let composite = library.makeFunction(name: "storeComposite"),
              let brightState = try? device.makeComputePipelineState(function: bright),
              let compositeState = try? device.makeComputePipelineState(function: composite) else { return }
        brightPipeline = brightState
        compositePipeline = compositeState
        let kernel = MPSImageGaussianBlur(device: device, sigma: StorePostProcess.radius)
        kernel.edgeMode = .clamp
        blur = kernel
    }

    func encode(source: any MTLTexture, target: any MTLTexture,
                commandBuffer: any MTLCommandBuffer, device: any MTLDevice) -> Bool {
        prepare(device: device)
        let readableFormat: Bool
        switch source.pixelFormat {
        case .rgba16Float, .rgba8Unorm, .rgba8Unorm_srgb,
             .bgra8Unorm, .bgra8Unorm_srgb, .rgb10a2Unorm:
            readableFormat = true
        default:
            readableFormat = false
        }
        guard readableFormat, source.pixelFormat == target.pixelFormat,
              source.width == target.width, source.height == target.height,
              source.textureType == .type2D, target.textureType == .type2D,
              source.usage.contains(.shaderRead), target.usage.contains(.shaderWrite),
              source.sampleCount == 1, target.sampleCount == 1 else { return false }

        lock.lock()
        guard let brightPipeline, let compositePipeline, let blur else {
            lock.unlock()
            return false
        }
        let width = max(1, (source.width + 3) / 4)
        let height = max(1, (source.height + 3) / 4)
        if width != slotWidth || height != slotHeight {
            // Busy slots are retained by their completion handlers until the GPU
            // finishes; the new size gets a fresh pool.
            slots.removeAll()
            slotWidth = width
            slotHeight = height
        }
        let index: Int
        if let free = slots.firstIndex(where: { !$0.busy }) {
            index = free
            slots[index].busy = true
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let brightTexture = device.makeTexture(descriptor: descriptor),
                  let blurredTexture = device.makeTexture(descriptor: descriptor) else {
                lock.unlock()
                return false
            }
            index = slots.count
            slots.append(Slot(bright: brightTexture, blurred: blurredTexture, busy: true))
        }
        let brightTexture = slots[index].bright
        let blurredTexture = slots[index].blurred
        lock.unlock()

        guard let extract = commandBuffer.makeComputeCommandEncoder() else {
            release(brightTexture)
            return false
        }
        extract.setComputePipelineState(brightPipeline)
        extract.setTexture(source, index: 0)
        extract.setTexture(brightTexture, index: 1)
        var threshold = StorePostProcess.threshold
        extract.setBytes(&threshold, length: MemoryLayout<Float>.size, index: 0)
        extract.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        extract.endEncoding()

        // Encoding is serialized because the MPS kernel is shared by frames.
        lock.lock()
        blur.encode(commandBuffer: commandBuffer, sourceTexture: brightTexture,
                    destinationTexture: blurredTexture)
        lock.unlock()

        guard let composite = commandBuffer.makeComputeCommandEncoder() else {
            release(brightTexture)
            return false
        }
        composite.setComputePipelineState(compositePipeline)
        composite.setTexture(source, index: 0)
        composite.setTexture(blurredTexture, index: 1)
        composite.setTexture(target, index: 2)
        var intensity = StorePostProcess.intensity
        composite.setBytes(&intensity, length: MemoryLayout<Float>.size, index: 0)
        composite.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                  threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        composite.endEncoding()
        commandBuffer.addCompletedHandler { [self] _ in release(brightTexture) }
        return true
    }

    private func release(_ texture: any MTLTexture) {
        lock.lock()
        if let index = slots.firstIndex(where: { $0.bright === texture }) {
            slots[index].busy = false
        }
        lock.unlock()
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void storeBright(texture2d<float, access::read> source [[texture(0)]],
                            texture2d<float, access::write> bright [[texture(1)]],
                            constant float &threshold [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= bright.get_width() || gid.y >= bright.get_height()) return;
        uint2 p = gid * 4;
        float3 sum = 0.0;
        for (uint y = 0; y < 4; ++y) {
            for (uint x = 0; x < 4; ++x) {
                uint2 xy = min(p + uint2(x, y),
                               uint2(source.get_width() - 1, source.get_height() - 1));
                sum += source.read(xy).rgb;
            }
        }
        float3 color = sum * (1.0 / 16.0);
        float luminance = dot(color, float3(0.2126, 0.7152, 0.0722));
        float excess = max(luminance - threshold, 0.0);
        bright.write(float4(color * excess / max(luminance, 0.001), 1.0), gid);
    }

    kernel void storeComposite(texture2d<float, access::read> source [[texture(0)]],
                               texture2d<float, access::sample> glow [[texture(1)]],
                               texture2d<float, access::write> target [[texture(2)]],
                               constant float &intensity [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge,
                                        filter::linear);
        float2 uv = (float2(gid) + 0.5) /
                    float2(target.get_width(), target.get_height());
        float4 original = source.read(gid);
        float3 color = original.rgb + glow.sample(linearSampler, uv).rgb * intensity;
        // Gently compress only bright values and give midtones a slight warm cast.
        color /= 1.0 + max(color - 0.78, 0.0) * 0.10;
        color *= float3(1.012, 1.003, 0.990);
        target.write(float4(color, original.a), gid);
    }
    """
}

#endif
