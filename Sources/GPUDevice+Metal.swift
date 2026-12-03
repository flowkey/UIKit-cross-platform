#if os(macOS)
import Metal
import QuartzCore
import class AppKit.NSView

final class MetalTexture: GPUTexture {
    let texture: any MTLTexture
    var width: Int { texture.width }
    var height: Int { texture.height }
    let format: GPUTextureFormat
    var mipLevelCount: Int { texture.mipmapLevelCount }

    init(_ texture: any MTLTexture, format: GPUTextureFormat) {
        self.texture = texture
        self.format = format
    }
}

/// The renderer's device on Metal.
///
/// It draws into a `CAMetalLayer` that hosts the window's content view.
@MainActor
final class MetalGPUDevice: GPUDevice {
    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let library: any MTLLibrary
    private var pipelines: [MTLPixelFormat: any MTLRenderPipelineState] = [:]

    private let linearSampler: any MTLSamplerState
    private let trilinearSampler: any MTLSamplerState
    /// Bound where a batch has no texture or mask, so the shader's bindings are always valid.
    private let emptyTexture: any MTLTexture

    /// Copies and mipmap generation for the next frame, run before its passes.
    private var pendingBlits: [(any MTLBlitCommandEncoder) -> Void] = []
    private var screenLayer: CAMetalLayer?

    let maxTextureSize = 16384

    init?() {
        guard
            let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: MetalLayerShaders.source, options: nil)
        else {
            return nil
        }

        self.device = device
        self.queue = queue
        self.library = library

        func sampler(mipmapped: Bool) -> (any MTLSamplerState)? {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = .linear
            descriptor.magFilter = .linear
            descriptor.mipFilter = mipmapped ? .linear : .notMipmapped
            descriptor.sAddressMode = .clampToEdge
            descriptor.tAddressMode = .clampToEdge

            return device.makeSamplerState(descriptor: descriptor)
        }

        let emptyDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )

        guard
            let linearSampler = sampler(mipmapped: false),
            let trilinearSampler = sampler(mipmapped: true),
            let emptyTexture = device.makeTexture(descriptor: emptyDescriptor)
        else {
            return nil
        }

        self.linearSampler = linearSampler
        self.trilinearSampler = trilinearSampler
        self.emptyTexture = emptyTexture
    }

    /// Makes `view`'s backing layer the screen.
    func attach(to view: NSView, scale: CGFloat) {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = false
        layer.contentsScale = scale

        view.wantsLayer = true
        view.layer = layer
        screenLayer = layer
    }

    func detachScreen() {
        screenLayer = nil
    }

    /// Metal frees a texture itself once the command buffers using it have completed.
    func freeReleasedResources() {}

    var screenPixelSize: (width: Int, height: Int)? {
        guard let screenLayer else {
            return nil
        }

        let size = screenLayer.bounds.size
        let width = Int((size.width * screenLayer.contentsScale).rounded())
        let height = Int((size.height * screenLayer.contentsScale).rounded())
        guard width > 0, height > 0 else {
            return nil
        }

        return (width, height)
    }

    // MARK: Textures

    func makeTexture(
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipmapped: Bool,
        isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?,
        bytesPerRow: Int
    ) -> GPUTexture? {
        guard width > 0, height > 0, width <= maxTextureSize, height <= maxTextureSize else {
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.pixelFormat(format),
            width: width,
            height: height,
            mipmapped: mipmapped
        )

        descriptor.storageMode = .private
        descriptor.usage = isRenderTarget ? [.shaderRead, .renderTarget] : .shaderRead
        if format == .luminanceAlpha8 {
            descriptor.swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .green)
        }

        guard let metalTexture = device.makeTexture(descriptor: descriptor) else {
            return nil
        }

        let texture = MetalTexture(metalTexture, format: format)
        if let pixels {
            replacePixels(of: texture, with: pixels, bytesPerRow: bytesPerRow)
        }

        return texture
    }

    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int) {
        guard
            let texture = texture as? MetalTexture,
            let baseAddress = pixels.baseAddress,
            let staging = device.makeBuffer(
                bytes: baseAddress,
                length: bytesPerRow * texture.height,
                options: .storageModeShared
            )
        else {
            return
        }

        let target = texture.texture
        pendingBlits.append { encoder in
            encoder.copy(
                from: staging,
                sourceOffset: 0,
                sourceBytesPerRow: bytesPerRow,
                sourceBytesPerImage: bytesPerRow * target.height,
                sourceSize: MTLSize(width: target.width, height: target.height, depth: 1),
                to: target,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin()
            )

            if target.mipmapLevelCount > 1 {
                encoder.generateMipmaps(for: target)
            }
        }
    }

    func mipmappedCopy(of texture: GPUTexture) -> GPUTexture? {
        guard
            let source = texture as? MetalTexture,
            let copy = makeTexture(
                width: source.width,
                height: source.height,
                format: source.format,
                mipmapped: true,
                isRenderTarget: false,
                pixels: nil,
                bytesPerRow: 0
            ) as? MetalTexture
        else {
            return nil
        }

        let sourceTexture = source.texture
        let copyTexture = copy.texture
        pendingBlits.append { encoder in
            encoder.copy(
                from: sourceTexture,
                sourceSlice: 0,
                sourceLevel: 0,
                to: copyTexture,
                destinationSlice: 0,
                destinationLevel: 0,
                sliceCount: 1,
                levelCount: 1
            )

            encoder.generateMipmaps(for: copyTexture)
        }

        return copy
    }

    func readPixels(of texture: GPUTexture) -> [UInt8]? {
        guard let source = texture as? MetalTexture else {
            return nil
        }

        let target = source.texture
        let bytesPerPixel = source.format.bytesPerPixel
        let bytesPerRow = target.width * bytesPerPixel
        guard
            let buffer = device.makeBuffer(length: bytesPerRow * target.height, options: .storageModeShared),
            let commandBuffer = queue.makeCommandBuffer(),
            let encoder = commandBuffer.makeBlitCommandEncoder()
        else {
            return nil
        }

        runPendingBlits(encoder)
        encoder.copy(
            from: target,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: target.width, height: target.height, depth: 1),
            to: buffer,
            destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow,
            destinationBytesPerImage: bytesPerRow * target.height
        )

        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytes = UnsafeRawBufferPointer(start: buffer.contents(), count: bytesPerRow * target.height)
        return source.format.rgba(bytes)
    }

    private func runPendingBlits(_ encoder: any MTLBlitCommandEncoder) {
        for blit in pendingBlits {
            blit(encoder)
        }

        pendingBlits.removeAll()
    }

    static func pixelFormat(_ format: GPUTextureFormat) -> MTLPixelFormat {
        switch format {
        case .rgba8: .rgba8Unorm
        case .bgra8: .bgra8Unorm
        case .luminanceAlpha8: .rg8Unorm
        case .alpha8: .a8Unorm
        }
    }

    // MARK: Frames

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
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.colorAttachments[0].storeAction = .store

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
        for attribute in 0 ..< 6 {
            vertexDescriptor.attributes[attribute].format = .float4
            vertexDescriptor.attributes[attribute].offset = attribute * 16
            vertexDescriptor.attributes[attribute].bufferIndex = 0
        }

        vertexDescriptor.layouts[0].stride = GPUVertex.stride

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
