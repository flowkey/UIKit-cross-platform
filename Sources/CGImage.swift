internal import SDL
internal import SDL_gpu

public class CGImage {
    /// Be careful using this pointer e.g. for another CGImage instance.
    /// You will have to manually adjust its pointee's reference count.
    var rawPointer: UnsafeMutablePointer<GPU_Image> {
        didSet { Task { @MainActor in CALayer.layerTreeIsDirty = true } }
    }

    /// Stores the compressed image `Data` this `CGImage` was inited with (if any).
    /// This allows us to recreate the image if our OpenGL Context gets killed (esp. relevant for Android)
    private let sourceData: Data?

    /// Which GL context this image was born into: "was I born into the context that's still alive?"
    private var contextGeneration: UInt64

    public let width: Int
    public let height: Int
    public let bitsPerPixel: Int
    public private(set) var alphaInfo: CGImageAlphaInfo

    /**
     Initialize a `CGImage` by passing a reference to a `GPU_Image`, which is usually the result of SDL_gpu's `GPU_*Image*` creation functions. May be null.
     The second parameter provides the compressed image source data (in PNG, JPG etc. format). The source data will be used to recreate the `GPU_Image` if the GLContext has been invalidated (which happens quite commonly on Android). Not providing source data means you will have to recreate the `CGImage` yourself if it fails to render, usually by overriding your `CALayer`'s display() method.
     */
    internal init?(_ pointer: UnsafeMutablePointer<GPU_Image>?, sourceData: Data?) {
        guard let pointer = pointer else {
            // We check for GPU errors on render, so clear any error that may have caused GPU_Image to be nil.
            // It's possible there are unrelated errors on the stack at this point, but we immediately catch and
            // handle any errors that interest us *when they occur*, so it's fine to clear unrelated ones here.
            Task { @MainActor in UIScreen.main?.clearErrors() }
            return nil
        }

        self.sourceData = sourceData
        self.contextGeneration = UIScreen.contextGeneration
        rawPointer = pointer

        GPU_SetSnapMode(rawPointer, GPU_SNAP_POSITION_AND_DIMENSIONS)
        GPU_SetBlendMode(rawPointer, GPU_BLEND_NORMAL_FACTOR_ALPHA)
        GPU_SetImageFilter(rawPointer, GPU_FILTER_LINEAR)

        width = Int(rawPointer.pointee.w)
        height = Int(rawPointer.pointee.h)
        bitsPerPixel = 8 * Int(rawPointer.pointee.bytes_per_pixel)
        alphaInfo = switch rawPointer.pointee.bytes_per_pixel {
        case 1: .alphaOnly
        case 2, 4: .last
        default: .none
        }
    }

    internal convenience init?(_ sourceData: Data) {
        var data = sourceData

        guard let gpuImagePtr = data.withUnsafeMutableBytes({ buffer -> UnsafeMutablePointer<GPU_Image>? in
            var width: Int32 = 0
            var height: Int32 = 0
            var channels: Int32 = 4

            #if os(Android)
            // Android natively supports 2-channel textures. Use them to save 50% (GPU) RAM.
            let data = stbi_load_from_memory(buffer.baseAddress, Int32(buffer.count), &width, &height, &channels, 0)

            let format: GPU_FormatEnum = switch channels {
            case 1: GPU_FORMAT_ALPHA
            case 2: GPU_FORMAT_LUMINANCE_ALPHA
            case 3: GPU_FORMAT_RGB
            case 4: GPU_FORMAT_RGBA
            default: fatalError()
            }
            #elseif os(macOS)
            // OpenGL on macOS does not natively support 2-channel textures (`unit 0 GLD_TEXTURE_INDEX_2D is unloadable`).
            // Instead, force `stb_image` to load all images as if they had 4 channels.
            // This is more compatible, but requires more memory.
            let data = stbi_load_from_memory(buffer.baseAddress, Int32(buffer.count), &width, &height, nil, channels)
            let format = GPU_FORMAT_RGBA
            #endif

            let img = GPU_CreateImage(UInt16(width), UInt16(height), format)
            GPU_UpdateImageBytes(img, nil, data, width * channels)
            data?.deallocate()

            return img
        }) else { return nil }

        self.init(gpuImagePtr, sourceData: data)
    }

    convenience init?(surface: UnsafeMutablePointer<SDLSurface>) {
        guard let pointer = GPU_CopyImageFromSurface(surface) else { return nil }
        self.init(pointer, sourceData: nil)
    }

    public convenience init?(width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        guard let pointer = GPU_CreateImage(UInt16(width), UInt16(height), GPU_FORMAT_RGBA) else { return nil }
        self.init(pointer, sourceData: nil)
    }

    public func replacePixels(with bytes: UnsafePointer<UInt8>, bytesPerPixel: Int, bytesPerRow: Int? = nil) {
        var rect = GPU_Rect(x: 0, y: 0, w: Float(rawPointer.pointee.w), h: Float(rawPointer.pointee.h))
        GPU_UpdateImageBytes(rawPointer, &rect, bytes, Int32(bytesPerRow ?? Int(rawPointer.pointee.w) * bytesPerPixel))
        // Otherwise the mip chain keeps serving the pixels we just replaced.
        if rawPointer.pointee.has_mipmaps { GPU_GenerateMipmaps(rawPointer) }
    }

    public var bitsPerComponent: Int { 8 }
    public var bytesPerRow: Int { width * bitsPerPixel / 8 }
    public var byteOrderInfo: CGImageByteOrderInfo { .orderDefault }

    /// Decodes the source data on the CPU, in stb_image's R,G,B,A order at the texture's channel count, as reading the texture back needs the GL context.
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

    /// Builds an image from premultiplied-RGBA bytes (R,G,B,A in memory, alpha-premultiplied), composited with
    /// premultiplied blending. Mirrors the iOS CoreGraphics factory of the same name so callers have one path.
    public static func premultipliedRGBA(_ bytes: UnsafePointer<UInt8>, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0,
              let pointer = GPU_CreateImage(UInt16(width), UInt16(height), GPU_FORMAT_RGBA) else { return nil }
        var rect = GPU_Rect(x: 0, y: 0, w: Float(width), h: Float(height))
        GPU_UpdateImageBytes(pointer, &rect, bytes, Int32(width) * 4)
        guard let image = CGImage(pointer, sourceData: nil) else { return nil }
        GPU_SetBlendMode(image.rawPointer, GPU_BLEND_PREMULTIPLIED_ALPHA)
        image.alphaInfo = .premultipliedLast
        return image
    }

    private var minificationFilter: CALayerContentsFilter = .linear

    internal func setMinificationFilter(_ filter: CALayerContentsFilter) {
        guard filter != minificationFilter else { return }
        minificationFilter = filter
        applyMinificationFilter()
    }

    private func applyMinificationFilter() {
        switch minificationFilter {
        case .linear:
            GPU_SetImageFilter(rawPointer, GPU_FILTER_LINEAR)
        case .trilinear:
            if !rawPointer.pointee.has_mipmaps { GPU_GenerateMipmaps(rawPointer) }
            // Generating leaves the texture picking a single nearest mip level, so set the blending filter after.
            GPU_SetImageFilter(rawPointer, GPU_FILTER_LINEAR_MIPMAP)
        }
    }

    /// Recreate the underlying `GPU_Image` (`self.rawPointer`) from this `CGImage`'s source data if possible.
    /// - Returns: `true`, if it was possible to recreate the image. Or `false`, if there was no underlying source data, or when SDL_gpu could not decode that data.
    internal func reloadFromSourceData() -> Bool {
        guard let sourceData = sourceData, let newImage = CGImage(sourceData) else {
            return false
        }

        // Free the old GPU_Image before replacing it (this may be our last chance)
        if contextGeneration == UIScreen.contextGeneration {
            GPU_FreeImage(rawPointer)
        }

        // If we don't increase the new image's refcount it will be deinited along
        // with the CGImageRef that goes out of scope at the end of this function.
        newImage.rawPointer.pointee.refcount += 1

        self.rawPointer = newImage.rawPointer
        self.contextGeneration = newImage.contextGeneration
        applyMinificationFilter()

        return true
    }

    deinit {
        // `GPU_FreeImage` makes GL calls that are only valid on the main (GL) thread, and only
        // while a context exists. `CGImage` isn't `@MainActor`, so it can be released off-main or
        // after teardown — hop to the main actor and skip the free if the screen is already gone.
        let pointer = rawPointer
        let generation = contextGeneration
        Task { @MainActor in
            guard UIScreen.main != nil, generation == UIScreen.contextGeneration else { return }
            GPU_FreeImage(pointer)
        }
    }

    public func pngData() -> Data? {
        guard let surface = GPU_CopySurfaceFromImage(rawPointer) else { return nil }
        defer { SDL_FreeSurface(surface) }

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

        let uncompressedSize = Int(surface.pointee.w * surface.pointee.h) * Int(surface.pointee.format.pointee.BytesPerPixel)
        let data = [UInt8](unsafeUninitializedCapacity: uncompressedSize) { buffer, initializedCount in
            var info = ArrayInitInfo(buffer: buffer, initializedCount: initializedCount)
            stbi_write_png_to_func(pngWritingFunc, &info, surface.pointee.w, surface.pointee.h, Int32(surface.pointee.format.pointee.BytesPerPixel), surface.pointee.pixels, surface.pointee.pitch)
            initializedCount = info.initializedCount
        }

        return data.count > 0 ? data : nil
    }
}

public enum CGImageAlphaInfo: UInt32 {
    case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly
}

public enum CGImageByteOrderInfo: UInt32 {
    case orderMask = 0x7000, orderDefault = 0, order16Little = 0x1000, order32Little = 0x2000, order16Big = 0x3000, order32Big = 0x4000
}
