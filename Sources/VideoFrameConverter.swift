#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan

/// Draws decoded video frames into textures as opaque RGB.
///
/// Imported frames are hardware buffers in a decoder's YCbCr format. The format's conversion is a sampler fixed into
/// the pipeline, so each format has its own pipeline. Copied frames are uploaded into a texture for each plane, which
/// one pipeline converts with the stream's matrix.
@MainActor
final class VideoFrameConverter {
    let device: VulkanDevice
    private let library: VulkanShaderLibrary
    private var pipelines: [Pipeline] = []
    private var madePlanesPipeline: VulkanPipeline?
    /// The textures copied planes are uploaded into: luma, then interleaved chroma or Cb and Cr.
    private var planeTextures: [VulkanTexture] = []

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

            // The shader's chroma order: Cb and Cr planes, Cb, Cr pairs, or Cr, Cb pairs. Pairs fill both chroma slots.
            let chromaOrder: Float = switch planes.chroma {
            case .planar: 0
            case .interleaved(_, crIsFirst: false): 1
            case .interleaved(_, crIsFirst: true): 2
            }

            let conversion = color.ycbcrToRGB(pictureHeight: frame.pictureHeight)
            draw(
                into: target,
                with: pipeline,
                textures: [textures[0], textures[1], textures[textures.count - 1]],
                uniforms: [frame.crop] + conversion + [SIMD4(chromaOrder, 0, 0, 0)]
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
            textureSlots: Array(repeating: GPUTextureSlot(fixedSampler: sampler), count: 3),
            colorFormat: .bgra8Unorm,
            sampleCount: 1,
            colorOutput: .replace,
            stencil: nil
        )

        madePlanesPipeline = device.makePipeline(descriptor)
        return madePlanesPipeline
    }

    /// Uploads `planes` into the plane textures, made again when the planes' sizes or layout change.
    private func upload(_ planes: VideoPlanes) -> [VulkanTexture]? {
        let layout = planes.layout
        let uploads: [(pixels: [UInt8], width: Int, height: Int, format: GPUTextureFormat)] = switch planes.chroma {
        case .interleaved(let pairs, _):
            [
                (planes.luma, layout.width, layout.height, .alpha8Unorm),
                (pairs, layout.chromaWidth, layout.chromaHeight, .luminanceAlpha8Unorm),
            ]
        case .planar(let cb, let cr):
            [
                (planes.luma, layout.width, layout.height, .alpha8Unorm),
                (cb, layout.chromaWidth, layout.chromaHeight, .alpha8Unorm),
                (cr, layout.chromaWidth, layout.chromaHeight, .alpha8Unorm),
            ]
        }

        let texturesFit = planeTextures.count == uploads.count && zip(planeTextures, uploads).allSatisfy {
            $0.width == $1.width && $0.height == $1.height && $0.format == $1.format
        }

        if !texturesFit {
            planeTextures = uploads.compactMap { upload in
                let descriptor = GPUTextureDescriptor(
                    width: upload.width,
                    height: upload.height,
                    format: upload.format,
                    isMipmapped: false,
                    sampleCount: 1,
                    usage: .sampled
                )

                return device.makeTexture(descriptor)
            }
        }

        guard planeTextures.count == uploads.count else {
            planeTextures = []
            return nil
        }

        for (texture, upload) in zip(planeTextures, uploads) {
            upload.pixels.withUnsafeBytes {
                device.replacePixels(of: texture, with: $0, bytesPerRow: upload.width * upload.format.bytesPerPixel)
            }
        }

        return planeTextures
    }
}
#endif
