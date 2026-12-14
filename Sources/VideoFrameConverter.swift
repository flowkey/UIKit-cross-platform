#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan

/// Draws decoded video frames into textures as opaque RGB.
///
/// Imported frames are hardware buffers in a decoder's YCbCr format. The format's conversion is a sampler fixed into
/// the pipeline, so each format has its own pipeline. Copied frames are uploaded into a luma and a chroma texture,
/// which one pipeline converts with the stream's matrix.
@MainActor
final class VideoFrameConverter {
    let device: VulkanDevice
    private let library: VulkanShaderLibrary
    private var pipelines: [Pipeline] = []
    private var madePlanesPipeline: VulkanPipeline?
    private var planeTextures: (luma: VulkanTexture, chroma: VulkanTexture)?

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
        switch frame.pixels {
        case .imported(let texture, let sampler, _):
            guard let pipeline = pipelines.first(where: { $0.sampler === sampler }) else {
                return
            }

            device.acquireFromProducer(texture)
            draw(into: target, with: pipeline.pipeline, textures: [texture], uniforms: [frame.crop])

        case .planes(let planes, let color):
            guard let pipeline = planesPipeline(), let textures = upload(planes) else {
                return
            }

            let conversion = color.ycbcrToRGB(pictureHeight: frame.pictureHeight)
            draw(
                into: target,
                with: pipeline,
                textures: [textures.luma, textures.chroma],
                uniforms: [frame.crop] + conversion
            )
        }
    }

    private func draw(
        into target: VulkanTexture,
        with pipeline: VulkanPipeline,
        textures: [VulkanTexture],
        uniforms: [SIMD4<Float>]
    ) {
        let pass = GPURenderPass<VulkanTexture, VulkanDrawable>(
            target: .texture(target),
            multisampledColor: nil,
            stencil: nil,
            clearColor: GPUColor(red: 0, green: 0, blue: 0, alpha: 1),
            area: nil
        )

        do {
            try device.beginPass(pass)
        } catch {
            return
        }

        defer { device.endPass() }
        device.setPipeline(pipeline)
        device.setTextures(textures.map { GPUTextureBinding(texture: $0, sampler: nil) })
        uniforms.withUnsafeBytes {
            device.setUniformBytes($0)
        }

        // One triangle covering the target, made in the vertex shader.
        device.draw(vertexCount: 3, instanceCount: 1, firstVertex: 0, firstInstance: 0)
    }

    /// The pipeline converting copied planes, made and kept on first use. Nil when the device cannot make one.
    private func planesPipeline() -> VulkanPipeline? {
        if let madePlanesPipeline {
            return madePlanesPipeline
        }

        let library = VulkanShaderLibrary(
            device: device,
            vertex: VulkanVideoPlanesShaders.vertex,
            fragment: VulkanVideoPlanesShaders.fragment
        )

        let linear = GPUSamplerDescriptor(filtersLinearly: true, filtersMipmapsLinearly: false)
        guard let library, let sampler = device.makeSampler(linear) else {
            return nil
        }

        let descriptor = GPUPipelineDescriptor(
            library: library,
            vertexFunction: "main",
            fragmentFunction: "main",
            vertexBuffers: [],
            textureSlots: [GPUTextureSlot(fixedSampler: sampler), GPUTextureSlot(fixedSampler: sampler)],
            colorFormat: .bgra8Unorm,
            sampleCount: 1,
            colorOutput: .replace,
            stencil: nil
        )

        madePlanesPipeline = device.makePipeline(descriptor)
        return madePlanesPipeline
    }

    /// Uploads `planes` into the plane textures, made again when the planes' size changes.
    private func upload(_ planes: VideoPlanes) -> (luma: VulkanTexture, chroma: VulkanTexture)? {
        if planeTextures?.luma.width != planes.width || planeTextures?.luma.height != planes.height {
            planeTextures = nil
            let luma = GPUTextureDescriptor(
                width: planes.width,
                height: planes.height,
                format: .alpha8Unorm,
                isMipmapped: false,
                sampleCount: 1,
                usage: .sampled
            )

            let chroma = GPUTextureDescriptor(
                width: planes.chromaWidth,
                height: planes.chromaHeight,
                format: .luminanceAlpha8Unorm,
                isMipmapped: false,
                sampleCount: 1,
                usage: .sampled
            )

            if let luma = device.makeTexture(luma), let chroma = device.makeTexture(chroma) {
                planeTextures = (luma, chroma)
            }
        }

        guard let planeTextures else {
            return nil
        }

        planes.luma.withUnsafeBytes {
            device.replacePixels(of: planeTextures.luma, with: $0, bytesPerRow: planes.width)
        }

        planes.chroma.withUnsafeBytes {
            device.replacePixels(of: planeTextures.chroma, with: $0, bytesPerRow: planes.chromaWidth * 2)
        }

        return planeTextures
    }
}
#endif
