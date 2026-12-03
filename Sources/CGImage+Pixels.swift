internal import SDL
internal import Cstb_image

extension CGImage {
    /// Replaces every pixel with `bytes`, rows `bytesPerRow` apart, or tightly packed when that is nil.
    @MainActor
    public func replacePixels(with bytes: UnsafePointer<UInt8>, bytesPerPixel: Int, bytesPerRow: Int? = nil) {
        guard let texture else {
            return
        }

        let bytesPerRow = bytesPerRow ?? width * bytesPerPixel
        let pixels = UnsafeRawBufferPointer(start: bytes, count: bytesPerRow * height)
        GPU.device?.replacePixels(of: texture, with: pixels, bytesPerRow: bytesPerRow)
        CALayer.layerTreeIsDirty = true
    }

    /// Decodes the source data on the CPU, in stb_image's R, G, B, A order at the texture's channel count.
    public var dataProvider: CGDataProvider? {
        guard let sourceData else { return nil }
        var decodedWidth: Int32 = 0
        var decodedHeight: Int32 = 0
        guard let pixels = sourceData.withUnsafeBufferPointer({
            stbi_load_from_memory($0.baseAddress, Int32($0.count), &decodedWidth, &decodedHeight, nil, Int32(bitsPerPixel / 8))
        }) else { return nil }
        defer { stbi_image_free(pixels) }
        guard decodedWidth == width, decodedHeight == height else { return nil }
        return CGDataProvider(data: Data(UnsafeBufferPointer(start: pixels, count: bytesPerRow * height)))
    }

    /// The pixels as R, G, B, A bytes, top row first.
    ///
    /// They are decoded from the source data when it is RGBA, and read back from the GPU otherwise.
    @MainActor
    func rgbaPixels() -> [UInt8]? {
        if format == .rgba8, let decoded = dataProvider?.data {
            return [UInt8](decoded)
        }

        guard let texture else {
            return nil
        }

        return GPU.device?.readPixels(of: texture)
    }

    @MainActor
    public func pngData() -> Data? {
        guard var pixels = rgbaPixels() else {
            return nil
        }

        struct ArrayInitInfo {
            var buffer: UnsafeMutableBufferPointer<UInt8>
            var initializedCount: Int
        }

        let pngWritingFunc: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32) -> Void = { (outData, pngData, dataSize) in
            guard let pngData = pngData, dataSize > 0 else { return }

            let buffer = UnsafeMutableBufferPointer(start: pngData.assumingMemoryBound(to: UInt8.self), count: Int(dataSize))

            outData?.bindMemory(to: ArrayInitInfo.self, capacity: 1).pointee.initializedCount = Int(dataSize)
            _ = outData?.bindMemory(to: ArrayInitInfo.self, capacity: 1).pointee.buffer.initialize(from: buffer)
        }

        let data = [UInt8](unsafeUninitializedCapacity: pixels.count) { buffer, initializedCount in
            var info = ArrayInitInfo(buffer: buffer, initializedCount: initializedCount)
            stbi_write_png_to_func(pngWritingFunc, &info, Int32(width), Int32(height), 4, &pixels, Int32(width * 4))
            initializedCount = info.initializedCount
        }

        return data.count > 0 ? data : nil
    }
}
