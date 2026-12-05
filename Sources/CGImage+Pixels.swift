internal import SDL
internal import GPUCore
internal import Cstb_image

extension CGImage {
    /// The bytes of `width` x `height` pixels of `bytesPerPixel`. Nil when a factor isn't positive or it overflows.
    static func byteCount(width: Int, height: Int, bytesPerPixel: Int) -> Int? {
        guard width > 0, height > 0, bytesPerPixel > 0 else {
            return nil
        }

        let (bytesPerRow, rowOverflowed) = width.multipliedReportingOverflow(by: bytesPerPixel)
        let (byteCount, overflowed) = bytesPerRow.multipliedReportingOverflow(by: height)
        return rowOverflowed || overflowed ? nil : byteCount
    }

    /// Replaces every pixel with `bytes`, rows `bytesPerRow` apart, or tightly packed when that is nil.
    @MainActor
    public func replacePixels(with bytes: UnsafePointer<UInt8>, bytesPerPixel: Int, bytesPerRow: Int? = nil) {
        guard
            let texture,
            let packedBytesPerRow = Self.byteCount(width: width, height: 1, bytesPerPixel: bytesPerPixel),
            let byteCount = Self.byteCount(width: bytesPerRow ?? packedBytesPerRow, height: height, bytesPerPixel: 1)
        else {
            return
        }

        let pixels = UnsafeRawBufferPointer(start: bytes, count: byteCount)
        GPU.device?.replacePixels(of: texture, with: pixels, bytesPerRow: bytesPerRow ?? packedBytesPerRow)
        CALayer.layerTreeIsDirty = true
    }

    /// A mipmapped texture with `texture`'s pixels, copied on the GPU.
    @MainActor
    func mipmappedCopy(of texture: GPUPlatformDevice.Texture) -> GPUPlatformDevice.Texture? {
        let descriptor = GPUTextureDescriptor(
            width: texture.width,
            height: texture.height,
            format: texture.format,
            isMipmapped: true,
            sampleCount: 1,
            usage: .sampled
        )

        guard let device = GPU.device, let copy = device.makeTexture(descriptor) else {
            return nil
        }

        device.copy(texture, to: copy)
        device.generateMipmaps(of: copy)
        return copy
    }

    /// Decodes the source data on the CPU, in stb_image's R, G, B, A order at the texture's channel count.
    public var dataProvider: CGDataProvider? {
        guard let sourceData, let byteCount = Int32(exactly: sourceData.count) else {
            return nil
        }

        var decodedWidth: Int32 = 0
        var decodedHeight: Int32 = 0
        let channels = Int32(bitsPerPixel / 8)
        let decoded = stbi_load_from_memory(sourceData, byteCount, &decodedWidth, &decodedHeight, nil, channels)
        guard let decoded else {
            return nil
        }

        defer { stbi_image_free(decoded) }
        guard decodedWidth == width, decodedHeight == height else {
            return nil
        }

        return CGDataProvider(data: Data(UnsafeBufferPointer(start: decoded, count: bytesPerRow * height)))
    }

    /// The pixels as R, G, B, A bytes, top row first.
    ///
    /// They are decoded from the source data when it is RGBA, and read back from the GPU otherwise.
    @MainActor
    func rgbaPixels() -> [UInt8]? {
        if format == .rgba8Unorm, let decoded = dataProvider?.data {
            return [UInt8](decoded)
        }

        guard let texture else {
            return nil
        }

        return GPU.device?.readPixels(of: texture)
    }

    @MainActor
    public func pngData() -> Data? {
        guard
            let pixels = rgbaPixels(),
            let pngWidth = Int32(exactly: width),
            let pngHeight = Int32(exactly: height),
            let pngBytesPerRow = Int32(exactly: width * 4)
        else {
            return nil
        }

        let png = PNGBytes()
        let context = Unmanaged.passUnretained(png).toOpaque()
        let written = stbi_write_png_to_func(appendPNGBytes, context, pngWidth, pngHeight, 4, pixels, pngBytesPerRow)
        if written == 0 || png.bytes.isEmpty {
            return nil
        }

        return png.bytes
    }
}

/// The PNG that `stbi_write_png_to_func` writes, in the pieces it hands to `appendPNGBytes`.
private final class PNGBytes {
    var bytes: Data = []
}

private func appendPNGBytes(context: UnsafeMutableRawPointer?, bytes: UnsafeMutableRawPointer?, byteCount: Int32) {
    guard let context, let bytes, byteCount > 0 else {
        return
    }

    let png = Unmanaged<PNGBytes>.fromOpaque(context).takeUnretainedValue()
    png.bytes.append(contentsOf: UnsafeRawBufferPointer(start: bytes, count: Int(byteCount)))
}
