internal import GPUCore
#if os(macOS)
internal import GPUCoreMetal
#elseif os(Android)
internal import GPUCoreVulkan
#endif

extension GPUFrameEncoder {
    /// What a pass draws into, and how.
    struct PassTarget {
        var renderTarget: GPURenderTarget<GPUPlatformDevice.Texture, GPUPlatformDevice.Drawable>
        var size: GPUPixelSize
        var format: GPUTextureFormat
        /// Quarter turns clockwise of the drawable, `Target` in the layer shader. Textures are never turned.
        var quarterTurns: UInt32
    }

    /// Clears the pass's area to transparent and draws its batches.
    ///
    /// A pass without a target texture draws into the drawable, and is skipped when there is none.
    func encode(
        _ pass: GPUPass,
        drawable: GPUPlatformDevice.Drawable?,
        drawableSize: GPUPixelSize,
        vertexBuffer: GPUPlatformDevice.Buffer?
    ) {
        let target = passTarget(of: pass, drawable: drawable, drawableSize: drawableSize)
        guard let target, begin(pass, into: target) else {
            return
        }

        defer { device.endPass() }
        guard let vertexBuffer, let pipeline = pipeline(for: target.format) else {
            return
        }

        bind(pipeline, vertexBuffer: vertexBuffer, quarterTurns: target.quarterTurns)
        draw(pass.batches, targetSize: target.size)
    }

    /// Nil for the screen's pass when there is no drawable.
    private func passTarget(
        of pass: GPUPass,
        drawable: GPUPlatformDevice.Drawable?,
        drawableSize: GPUPixelSize
    ) -> PassTarget? {
        guard let texture = pass.target else {
            guard let drawable else {
                return nil
            }

            let quarterTurns = UInt32(clamping: drawable.quarterTurns)
            return PassTarget(
                renderTarget: .drawable(drawable),
                size: drawableSize,
                format: drawable.format,
                quarterTurns: quarterTurns
            )
        }

        return PassTarget(
            renderTarget: .texture(texture),
            size: GPUPixelSize(width: texture.width, height: texture.height),
            format: texture.format,
            quarterTurns: 0
        )
    }

    /// Begins the pass, cleared to transparent. False when the device refuses it.
    private func begin(_ pass: GPUPass, into target: PassTarget) -> Bool {
        let renderPass = GPURenderPass(
            target: target.renderTarget,
            multisampledColor: nil,
            stencil: nil,
            clearColor: GPUColor(red: 0, green: 0, blue: 0, alpha: 0),
            area: pass.area
        )

        do {
            try device.beginPass(renderPass)
            return true
        } catch {
            return false
        }
    }

    private func bind(
        _ pipeline: GPUPlatformDevice.Pipeline,
        vertexBuffer: GPUPlatformDevice.Buffer,
        quarterTurns: UInt32
    ) {
        device.setPipeline(pipeline)
        device.setVertexBuffer(vertexBuffer, offset: 0, slot: 0)
        withUnsafeBytes(of: quarterTurns) {
            device.setUniformBytes($0)
        }
    }

    /// Draws each batch with its textures and scissor. A batch without a scissor draws on the whole target.
    private func draw(_ batches: [GPUBatch], targetSize: GPUPixelSize) {
        let wholeTarget = GPUPixelRectangle(x: 0, y: 0, width: targetSize.width, height: targetSize.height)
        for batch in batches {
            let scissor = batch.scissor ?? wholeTarget
            if scissor.width <= 0 || scissor.height <= 0 {
                continue
            }

            let sampler = batch.filter == .trilinear ? trilinearSampler : linearSampler
            device.setTextures([
                GPUTextureBinding(texture: batch.texture ?? emptyTexture, sampler: sampler),
                GPUTextureBinding(texture: batch.mask ?? emptyTexture, sampler: linearSampler),
            ])

            device.setScissor(scissor)
            device.draw(
                vertexCount: batch.vertexCount,
                instanceCount: 1,
                firstVertex: batch.firstVertex,
                firstInstance: 0
            )
        }
    }

    /// The layer pipeline drawing into targets of `format`, made on first use.
    private func pipeline(for format: GPUTextureFormat) -> GPUPlatformDevice.Pipeline? {
        if let pipeline = pipelines[format] {
            return pipeline
        }

        // `GPUVertex` is seven float4 fields, at locations 0 to 6.
        let attributes = (0 ..< 7).map { GPUVertexAttribute(location: $0, format: .float32x4, offset: $0 * 16) }
        let vertexLayout = GPUVertexBufferLayout(
            stride: GPUVertex.stride,
            stepsPerInstance: false,
            attributes: attributes
        )

        // The image and its mask, each bound with its own sampler.
        let slot = GPUTextureSlot<GPUPlatformDevice.Sampler>(fixedSampler: nil)
        let descriptor = GPUPipelineDescriptor(
            library: shaders.library,
            vertexFunction: shaders.vertexFunction,
            fragmentFunction: shaders.fragmentFunction,
            vertexBuffers: [vertexLayout],
            textureSlots: [slot, slot],
            colorFormat: format,
            sampleCount: 1,
            colorOutput: .premultipliedOver,
            stencil: nil
        )

        let pipeline = device.makePipeline(descriptor)
        pipelines[format] = pipeline
        return pipeline
    }
}
