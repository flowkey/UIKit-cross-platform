#if os(macOS)
import Metal
import QuartzCore
import class AppKit.NSView

extension MetalGPUDevice {
    func draw(_ frame: GPUFrame) -> Bool {
        guard let screenLayer, let commandBuffer = queue.makeCommandBuffer() else {
            return false
        }

        let pixels = screenPixelSize ?? (1, 1)
        let drawableSize = CoreFoundation.CGSize(width: pixels.width, height: pixels.height)
        if screenLayer.drawableSize != drawableSize {
            screenLayer.drawableSize = drawableSize
        }

        if !pendingBlits.isEmpty, let encoder = commandBuffer.makeBlitCommandEncoder() {
            runPendingBlits(encoder)
            encoder.endEncoding()
        }

        let vertexBuffer = makeVertexBuffer(frame.vertices)
        var drawable: (any CAMetalDrawable)?
        for pass in frame.passes {
            let target: any MTLTexture
            if let texture = pass.target as? MetalTexture {
                target = texture.texture
            } else {
                guard let nextDrawable = screenLayer.nextDrawable() else {
                    commandBuffer.commit()
                    return false
                }

                drawable = nextDrawable
                target = nextDrawable.texture
            }

            encode(pass, into: target, vertexBuffer: vertexBuffer, commandBuffer: commandBuffer)
        }

        if let drawable {
            commandBuffer.present(drawable)
        }

        commandBuffer.commit()
        return drawable != nil
    }

    /// The frame's vertices in a shared buffer, nil when there are none.
    private func makeVertexBuffer(_ vertices: [GPUVertex]) -> (any MTLBuffer)? {
        vertices.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress, !vertices.isEmpty else {
                return nil
            }

            return device.makeBuffer(bytes: baseAddress, length: bytes.count, options: .storageModeShared)
        }
    }

    private func encode(
        _ pass: GPUPass,
        into target: any MTLTexture,
        vertexBuffer: (any MTLBuffer)?,
        commandBuffer: any MTLCommandBuffer
    ) {
        let descriptor = MTLRenderPassDescriptor()
        guard let colorAttachment = descriptor.colorAttachments[0] else {
            return
        }

        colorAttachment.texture = target
        colorAttachment.loadAction = .clear
        colorAttachment.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        colorAttachment.storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        defer { encoder.endEncoding() }
        guard let vertexBuffer, let pipeline = pipeline(for: target.pixelFormat) else {
            return
        }

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentSamplerState(linearSampler, index: 1)

        let fullTarget = MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height)
        for batch in pass.batches {
            let sampler = batch.filter == .trilinear ? trilinearSampler : linearSampler
            encoder.setFragmentTexture((batch.texture as? MetalTexture)?.texture ?? emptyTexture, index: 0)
            encoder.setFragmentTexture((batch.mask as? MetalTexture)?.texture ?? emptyTexture, index: 1)
            encoder.setFragmentSamplerState(sampler, index: 0)

            if let scissor = batch.scissor {
                let x = min(scissor.x, target.width)
                let y = min(scissor.y, target.height)
                let clipped = MTLScissorRect(
                    x: x,
                    y: y,
                    width: min(scissor.width, target.width - x),
                    height: min(scissor.height, target.height - y)
                )

                guard clipped.width > 0, clipped.height > 0 else {
                    continue
                }

                encoder.setScissorRect(clipped)
            } else {
                encoder.setScissorRect(fullTarget)
            }

            encoder.drawPrimitives(type: .triangle, vertexStart: batch.firstVertex, vertexCount: batch.vertexCount)
        }
    }

    private func pipeline(for format: MTLPixelFormat) -> (any MTLRenderPipelineState)? {
        if let pipeline = pipelines[format] {
            return pipeline
        }

        let vertexDescriptor = MTLVertexDescriptor()
        for attributeIndex in 0 ..< 6 {
            guard let attribute = vertexDescriptor.attributes[attributeIndex] else {
                return nil
            }

            attribute.format = .float4
            attribute.offset = attributeIndex * 16
            attribute.bufferIndex = 0
        }

        guard let layout = vertexDescriptor.layouts[0] else {
            return nil
        }

        layout.stride = GPUVertex.stride

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "layerVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "layerFragment")
        descriptor.vertexDescriptor = vertexDescriptor

        guard let colorAttachment = descriptor.colorAttachments[0] else {
            return nil
        }

        colorAttachment.pixelFormat = format
        colorAttachment.isBlendingEnabled = true
        colorAttachment.sourceRGBBlendFactor = .one
        colorAttachment.sourceAlphaBlendFactor = .one
        colorAttachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        colorAttachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }

        pipelines[format] = pipeline
        return pipeline
    }
}
#endif
