#if os(macOS)
import Metal
import QuartzCore
import class AppKit.NSView

extension MetalGPUDevice {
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
            pixels.holdsRows(
                texture.height,
                bytesPerRow: bytesPerRow,
                packedBytesPerRow: texture.width * texture.format.bytesPerPixel
            ),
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

    func runPendingBlits(_ encoder: any MTLBlitCommandEncoder) {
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
}
#endif
