internal import GPUCore

/// Draws the frames `GPURenderer` records with the layer shader.
///
/// It makes a pipeline for each target format on first use, and reuses one vertex buffer that grows to the largest
/// frame.
@MainActor
final class GPUFrameEncoder {
    let device: GPUPlatformDevice
    let shaders: GPULayerShaders
    let linearSampler: GPUPlatformDevice.Sampler
    let trilinearSampler: GPUPlatformDevice.Sampler
    /// Bound where a batch has no texture or mask, so both of the shader's texture slots are always bound.
    let emptyTexture: GPUPlatformDevice.Texture

    var pipelines: [GPUTextureFormat: GPUPlatformDevice.Pipeline] = [:]
    var vertexBuffer: GPUPlatformDevice.Buffer?

    init?(device: GPUPlatformDevice) {
        let linearDescriptor = GPUSamplerDescriptor(filtersLinearly: true, filtersMipmapsLinearly: false)
        let trilinearDescriptor = GPUSamplerDescriptor(filtersLinearly: true, filtersMipmapsLinearly: true)
        let emptyDescriptor = GPUTextureDescriptor(
            width: 1,
            height: 1,
            format: .rgba8Unorm,
            isMipmapped: false,
            sampleCount: 1,
            usage: .sampled
        )

        guard
            let shaders = GPULayerShaders(device: device),
            let linearSampler = device.makeSampler(linearDescriptor),
            let trilinearSampler = device.makeSampler(trilinearDescriptor),
            let emptyTexture = device.makeTexture(emptyDescriptor)
        else {
            return nil
        }

        self.device = device
        self.shaders = shaders
        self.linearSampler = linearSampler
        self.trilinearSampler = trilinearSampler
        self.emptyTexture = emptyTexture

        // Opaque white, so a batch that samples it by mistake keeps its color.
        withUnsafeBytes(of: UInt32.max) {
            device.replacePixels(of: emptyTexture, with: $0, bytesPerRow: 4)
        }
    }

    /// Draws `frame` and presents it on `surface`, whose drawables are `size` pixels.
    ///
    /// Returns false when the screen could not be drawn. The caller then draws the frame again later.
    func draw(_ frame: GPUFrame, into surface: GPUPlatformDevice.Surface, size: GPUPixelSize) -> Bool {
        do {
            try device.beginFrame()
        } catch {
            return false
        }

        let externalPasses = frame.externalPasses
        for externalPass in externalPasses {
            externalPass()
        }

        defer {
            device.afterSubmittedFrames { withExtendedLifetime(externalPasses) {} }
        }

        // Without a drawable only the screen's pass is skipped, so textures the frame draws into still get drawn.
        let drawable = try? device.nextDrawable(of: surface, size: size)
        let vertexBuffer = upload(frame.vertices)
        for pass in frame.passes {
            encode(pass, drawable: drawable, drawableSize: size, vertexBuffer: vertexBuffer)
        }

        let frameEnded = (try? device.endFrame()) != nil
        return frameEnded && drawable != nil
    }

    /// The frame's vertices in the vertex buffer, made larger when they don't fit. Nil when there are none.
    private func upload(_ vertices: [GPUVertex]) -> GPUPlatformDevice.Buffer? {
        let (byteCount, overflowed) = vertices.count.multipliedReportingOverflow(by: GPUVertex.stride)
        if vertices.isEmpty || overflowed {
            return nil
        }

        if (vertexBuffer?.byteCount ?? 0) < byteCount {
            vertexBuffer = device.makeBuffer(byteCount: byteCount)
        }

        guard let vertexBuffer else {
            return nil
        }

        vertices.withUnsafeBytes {
            device.write($0, to: vertexBuffer, at: 0)
        }

        return vertexBuffer
    }
}
