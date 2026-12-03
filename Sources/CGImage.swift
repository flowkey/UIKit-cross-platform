internal import SDL
internal import Cstb_image

/// The process's GPU device: Metal on macOS, Vulkan on Android.
///
/// It is made with the first texture or screen and lives as long as the process, so textures survive the screen being
/// torn down and made again.
@MainActor
enum GPU {
    private static var isMade = false
    private static var shared: GPUDevice?

    static var device: GPUDevice? {
        if !isMade {
            isMade = true
            shared = makeDevice()
        }

        return shared
    }

    private static func makeDevice() -> GPUDevice? {
        #if os(macOS)
        return MetalGPUDevice()
        #elseif os(Android)
        return VulkanGPUDevice()
        #else
        return nil
        #endif
    }
}

public class CGImage {
    /// Nil without a GPU device, as in unit tests.
    private(set) var texture: GPUTexture? {
        didSet { Task { @MainActor in CALayer.layerTreeIsDirty = true } }
    }

    /// The compressed image data this image was decoded from, if any, for `dataProvider`.
    private let sourceData: Data?

    public let width: Int
    public let height: Int
    public let bitsPerPixel: Int
    public private(set) var alphaInfo: CGImageAlphaInfo
    let format: GPUTextureFormat

    /// Whether the texture holds premultiplied colors, drawn as such.
    var isPremultiplied: Bool { alphaInfo == .premultipliedLast }
    private(set) var samplerFilter: GPUSamplerFilter = .linear

    @MainActor
    init?(
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        pixels: UnsafeRawBufferPointer?,
        bytesPerRow: Int,
        isRenderTarget: Bool = false,
        alphaInfo: CGImageAlphaInfo,
        sourceData: Data?
    ) {
        guard width > 0, height > 0 else {
            return nil
        }

        if let device = GPU.device {
            let texture = device.makeTexture(
                width: width,
                height: height,
                format: format,
                mipmapped: false,
                isRenderTarget: isRenderTarget,
                pixels: pixels,
                bytesPerRow: bytesPerRow
            )

            guard let texture else {
                return nil
            }

            self.texture = texture
        }

        self.width = width
        self.height = height
        self.format = format
        self.bitsPerPixel = format.bytesPerPixel * 8
        self.alphaInfo = alphaInfo
        self.sourceData = sourceData
    }

    /// Decodes PNG, JPEG and the other formats stb_image reads.
    ///
    /// One- and two-channel images keep as few bytes per pixel.
    @MainActor
    internal convenience init?(_ sourceData: Data) {
        var width: Int32 = 0
        var height: Int32 = 0
        var channels: Int32 = 0

        let decoded = sourceData.withUnsafeBufferPointer { buffer -> UnsafeMutablePointer<UInt8>? in
            let byteCount = Int32(buffer.count)
            guard stbi_info_from_memory(buffer.baseAddress, byteCount, &width, &height, &channels) != 0 else {
                return nil
            }

            // GPUs sample no three-byte format, so RGB is decoded as RGBA.
            if channels == 3 {
                channels = 4
            }

            return stbi_load_from_memory(buffer.baseAddress, byteCount, &width, &height, nil, channels)
        }

        guard let decoded else {
            return nil
        }

        defer { stbi_image_free(decoded) }

        let format: GPUTextureFormat = switch channels {
        case 1: .alpha8
        case 2: .luminanceAlpha8
        default: .rgba8
        }

        let bytesPerRow = Int(width) * format.bytesPerPixel
        self.init(
            width: Int(width),
            height: Int(height),
            format: format,
            pixels: UnsafeRawBufferPointer(start: decoded, count: bytesPerRow * Int(height)),
            bytesPerRow: bytesPerRow,
            alphaInfo: format == .alpha8 ? .alphaOnly : .last,
            sourceData: sourceData
        )
    }

    /// The surface's pixels with straight alpha, as SDL_ttf renders them.
    @MainActor
    convenience init?(surface: UnsafeMutablePointer<SDLSurface>) {
        // ABGR8888 is R, G, B, A in memory.
        let pixelFormat = UInt32(SDL_PIXELFORMAT_ABGR8888)
        let converted = SDL_CreateRGBSurfaceWithFormat(0, surface.pointee.w, surface.pointee.h, 32, pixelFormat)
        guard let converted else {
            return nil
        }

        defer { SDL_FreeSurface(converted) }

        SDL_SetSurfaceBlendMode(surface, SDL_BLENDMODE_NONE)
        SDL_UpperBlit(surface, nil, converted, nil)

        let pitch = Int(converted.pointee.pitch)
        self.init(
            width: Int(converted.pointee.w),
            height: Int(converted.pointee.h),
            format: .rgba8,
            pixels: UnsafeRawBufferPointer(start: converted.pointee.pixels, count: pitch * Int(converted.pointee.h)),
            bytesPerRow: pitch,
            alphaInfo: .last,
            sourceData: nil
        )
    }

    /// An image that can be drawn into with `GPURenderer.drawIntoTexture`, holding premultiplied colors.
    @MainActor
    public convenience init?(width: Int, height: Int) {
        self.init(
            width: width,
            height: height,
            format: .rgba8,
            pixels: nil,
            bytesPerRow: 0,
            isRenderTarget: true,
            alphaInfo: .premultipliedLast,
            sourceData: nil
        )
    }

    /// Replaces every pixel with `bytes`, tightly packed rows of the image's width.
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

    public var bitsPerComponent: Int { 8 }
    public var bytesPerRow: Int { width * bitsPerPixel / 8 }
    public var byteOrderInfo: CGImageByteOrderInfo { .orderDefault }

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

    /// Builds an image from premultiplied RGBA bytes, R, G, B, A in memory.
    ///
    /// It mirrors the iOS CoreGraphics factory of the same name, so callers have one path.
    @MainActor
    public static func premultipliedRGBA(_ bytes: UnsafePointer<UInt8>, width: Int, height: Int) -> CGImage? {
        CGImage(
            width: width,
            height: height,
            format: .rgba8,
            pixels: UnsafeRawBufferPointer(start: bytes, count: width * height * 4),
            bytesPerRow: width * 4,
            alphaInfo: .premultipliedLast,
            sourceData: nil
        )
    }

    @MainActor
    internal func setMinificationFilter(_ filter: CALayerContentsFilter) {
        switch filter {
        case .linear: samplerFilter = .linear

        case .trilinear:
            if let texture, texture.mipLevelCount == 1, let mipmapped = GPU.device?.mipmappedCopy(of: texture) {
                self.texture = mipmapped
            }

            samplerFilter = .trilinear
        }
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

public enum CGImageAlphaInfo: UInt32 {
    case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly
}

public enum CGImageByteOrderInfo: UInt32 {
    case orderMask = 0x7000, orderDefault = 0, order16Little = 0x1000, order32Little = 0x2000, order16Big = 0x3000, order32Big = 0x4000
}
