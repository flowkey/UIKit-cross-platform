#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan

/// Draws decoded video frames into textures as opaque RGB.
///
/// The frames are hardware buffers in a decoder's YCbCr format, or planes copied from the decoder and uploaded to a
/// texture of a standard YCbCr format. The format's conversion is a sampler fixed into the pipeline, so each format has
/// its own pipeline.
@MainActor
final class VideoFrameConverter {
    let device: VulkanDevice
    private let library: VulkanShaderLibrary
    private var pipelines: [Pipeline] = []
    /// The texture copied planes are uploaded to, and the sampler it was made for.
    private var planesTexture: (texture: VulkanTexture, sampler: VulkanSampler)?

    /// The pipeline converting frames of `format`, and the sampler fixed into it.
    struct Pipeline {
        let format: VulkanHardwareBufferFormat
        let sampler: VulkanSampler
        let pipeline: VulkanPipeline
    }

    /// A pipeline's sampler, which imports of buffers of `format` are made for.
    struct Sampler: Sendable {
        let format: VulkanHardwareBufferFormat
        let sampler: VulkanSampler
    }

    /// The samplers of the pipelines made so far.
    var samplers: [Sampler] {
        pipelines.map { Sampler(format: $0.format, sampler: $0.sampler) }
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
    func draw(_ frame: VideoFrame, into target: VulkanTexture) {
        guard let pipeline = pipelines.first(where: { $0.sampler === frame.sampler }) else {
            return
        }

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
        withUnsafeBytes(of: frame.crop) {
            device.setUniformBytes($0)
        }

        // One triangle covering the target, made in the vertex shader.
        device.draw(vertexCount: 3, instanceCount: 1, firstVertex: 0, firstInstance: 0)
    }

    /// A frame of `planes` uploaded to the planes texture, which is made again when the size or the sampler changes.
    ///
    /// Nil when the device cannot sample uploaded planes.
    func frame(uploading planes: VideoPlanes, color: VideoColor) -> VideoFrame? {
        let layout = planes.layout
        let pictureHeight = Int(layout.picture.bottom - layout.picture.top)
        let format = Self.format(ofPlanes: layout, color: color, pictureHeight: pictureHeight, context: device.context)
        guard let format, let sampler = pipeline(for: format)?.sampler else {
            return nil
        }

        let textureFits = planesTexture.map {
            $0.sampler === sampler && $0.texture.width == layout.width && $0.texture.height == layout.height
        } ?? false

        if !textureFits {
            let texture = device.makeTexture(planesWidth: layout.width, height: layout.height, sampler: sampler)
            planesTexture = texture.map { ($0, sampler) }
        }

        guard let texture = planesTexture?.texture else {
            return nil
        }

        planes.pixels.withUnsafeBytes { device.replacePlanes(of: texture, with: $0) }
        return VideoFrame(
            texture: texture,
            sampler: sampler,
            picture: layout.picture,
            width: Int32(layout.width),
            height: Int32(layout.height)
        )
    }
}
#endif
