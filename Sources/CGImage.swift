internal import SDL
internal import Cstb_image

public class CGImage {
    /// Nil without a GPU device, as in unit tests.
    private(set) var texture: GPUTexture? {
        didSet { Task { @MainActor in CALayer.layerTreeIsDirty = true } }
    }

    /// The compressed image data this image was decoded from, if any, for `dataProvider`.
    let sourceData: Data?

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
            guard
                let byteCount = Int32(exactly: buffer.count),
                stbi_info_from_memory(buffer.baseAddress, byteCount, &width, &height, &channels) != 0
            else {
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

    public var bitsPerComponent: Int { 8 }
    public var bytesPerRow: Int { width * bitsPerPixel / 8 }
    public var byteOrderInfo: CGImageByteOrderInfo { .orderDefault }

    /// Builds an image from premultiplied RGBA bytes, R, G, B, A in memory.
    ///
    /// It mirrors the iOS CoreGraphics factory of the same name, so callers have one path.
    @MainActor
    public static func premultipliedRGBA(_ bytes: UnsafePointer<UInt8>, width: Int, height: Int) -> CGImage? {
        guard let byteCount = byteCount(width: width, height: height, bytesPerPixel: 4) else {
            return nil
        }

        return CGImage(
            width: width,
            height: height,
            format: .rgba8,
            pixels: UnsafeRawBufferPointer(start: bytes, count: byteCount),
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
}

public enum CGImageAlphaInfo: UInt32 {
    case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly
}

public enum CGImageByteOrderInfo: UInt32 {
    case orderMask = 0x7000, orderDefault = 0, order16Little = 0x1000, order32Little = 0x2000, order16Big = 0x3000, order32Big = 0x4000
}
