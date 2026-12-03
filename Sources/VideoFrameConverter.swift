#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan

/// Draws decoded video frames into textures as opaque RGB.
///
/// The frames are hardware buffers in a decoder's YCbCr format. The format's conversion is a sampler fixed into the
/// pipeline, so each format has its own pipeline.
@MainActor
final class VideoFrameConverter {
    let device: VulkanDevice
    private let library: VulkanShaderLibrary
    private var pipelines: [Pipeline] = []

    /// The pipeline converting frames of `format`, and the sampler fixed into it.
    struct Pipeline {
        let format: VulkanHardwareBufferFormat
        let sampler: VulkanSampler
        let pipeline: VulkanPipeline
    }

    init?(device: VulkanDevice) {
        let library = VulkanShaderLibrary(
            device: device,
            vertex: VulkanVideoShaders.vertex,
            fragment: VulkanVideoShaders.fragment
        )

        guard let library else {
            return nil
        }

        self.device = device
        self.library = library
    }

    /// The pipeline for frames of `format`, made and kept on first use. Nil when the device cannot make one.
    func pipeline(for format: VulkanHardwareBufferFormat) -> Pipeline? {
        if let pipeline = pipelines.first(where: { $0.format == format }) {
            return pipeline
        }

        guard let sampler = device.makeSampler(hardwareBufferFormat: format) else {
            return nil
        }

        let descriptor = GPUPipelineDescriptor(
            library: library,
            vertexFunction: "main",
            fragmentFunction: "main",
            vertexBuffers: [],
            textureSlots: [GPUTextureSlot(fixedSampler: sampler)],
            colorFormat: .bgra8Unorm,
            sampleCount: 1,
            colorOutput: .replace,
            stencil: nil
        )

        guard let renderPipeline = device.makePipeline(descriptor) else {
            return nil
        }

        let pipeline = Pipeline(format: format, sampler: sampler, pipeline: renderPipeline)
        pipelines.append(pipeline)
        return pipeline
    }

    /// Draws `frame` over all of `target` in a pass of the frame being drawn.
    ///
    /// `crop` is the picture's origin and size in texture coordinates. The decoder may write the frame's buffer again
    /// once `afterSubmittedFrames` runs.
    func draw(_ frame: VideoFrameTexture, crop: SIMD4<Float>, into target: VulkanTexture, with pipeline: Pipeline) {
        let pass = GPURenderPass<VulkanTexture, VulkanDrawable>(
            target: .texture(target),
            multisampledColor: nil,
            stencil: nil,
            clearColor: GPUColor(red: 0, green: 0, blue: 0, alpha: 1),
            area: nil
        )

        device.acquireFromProducer(frame.texture)
        do {
            try device.beginPass(pass)
        } catch {
            return
        }

        defer { device.endPass() }
        device.setPipeline(pipeline.pipeline)
        device.setTextures([GPUTextureBinding(texture: frame.texture, sampler: nil)])
        withUnsafeBytes(of: crop) {
            device.setUniformBytes($0)
        }

        // One triangle covering the target, made in the vertex shader.
        device.draw(vertexCount: 3, instanceCount: 1, firstVertex: 0, firstInstance: 0)
    }
}
#endif
