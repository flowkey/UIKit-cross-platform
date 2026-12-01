/// The pixel layouts a texture holds. The one- and two-channel formats are sampled through a swizzle, as OpenGL's
/// `GL_ALPHA` and `GL_LUMINANCE_ALPHA` were: alpha only reads as (0, 0, 0, a), luminance-alpha as (l, l, l, a).
enum GPUTextureFormat {
    case rgba8, bgra8, luminanceAlpha8, alpha8

    var bytesPerPixel: Int {
        switch self {
        case .rgba8, .bgra8: 4
        case .luminanceAlpha8: 2
        case .alpha8: 1
        }
    }

    /// Tightly packed pixels of this format as R, G, B, A bytes.
    func rgba(_ bytes: UnsafeRawBufferPointer) -> [UInt8] {
        let pixelCount = bytes.count / bytesPerPixel
        var result = [UInt8](repeating: 0, count: pixelCount * 4)
        for pixel in 0 ..< pixelCount {
            switch self {
            case .rgba8:
                for channel in 0 ..< 4 { result[pixel * 4 + channel] = bytes[pixel * 4 + channel] }
            case .bgra8:
                result[pixel * 4] = bytes[pixel * 4 + 2]
                result[pixel * 4 + 1] = bytes[pixel * 4 + 1]
                result[pixel * 4 + 2] = bytes[pixel * 4]
                result[pixel * 4 + 3] = bytes[pixel * 4 + 3]
            case .luminanceAlpha8:
                for channel in 0 ..< 3 { result[pixel * 4 + channel] = bytes[pixel * 2] }
                result[pixel * 4 + 3] = bytes[pixel * 2 + 1]
            case .alpha8:
                result[pixel * 4 + 3] = bytes[pixel]
            }
        }
        return result
    }
}

/// A texture on the GPU device. Its storage is freed when the last reference goes, after the frames that use it have finished.
protocol GPUTexture: AnyObject {
    var width: Int { get }
    var height: Int { get }
    var format: GPUTextureFormat { get }
    var mipLevelCount: Int { get }
}

/// One vertex of the layer shader: position in clip space (`w` carries the layer's perspective), the point in the layer's
/// own coordinates the shapes and masks are evaluated at, texture coordinates, straight-alpha colour, the shape's rectangle
/// and parameters, and the mask's rectangle (all in layer coordinates).
struct GPUVertex {
    var position: SIMD4<Float>
    /// `xy`: layer coordinates, `zw`: texture coordinates.
    var localAndTexture: SIMD4<Float>
    var colour: SIMD4<Float>
    /// x, y, width, height of the rounded rectangle or shadow.
    var shapeRect: SIMD4<Float>
    /// Corner radius, border width (rounded rectangle) or blur radius (shadow), the `CACornerMask` bits, and `GPUDrawMode` bits.
    var shape: SIMD4<Float>
    /// x, y, width, height of the mask image.
    var maskRect: SIMD4<Float>

    static let stride = MemoryLayout<GPUVertex>.stride
}

/// What the layer shader draws for a vertex, in `GPUVertex.shape.w`.
struct GPUDrawMode: OptionSet {
    let rawValue: Int

    static let solid = GPUDrawMode([])
    static let textured = GPUDrawMode(rawValue: 1)
    static let roundedRect = GPUDrawMode(rawValue: 2)
    static let shadow = GPUDrawMode(rawValue: 3)
    /// The texture holds premultiplied colours.
    static let premultipliedTexture = GPUDrawMode(rawValue: 4)
    /// Multiplied by the mask texture's alpha.
    static let masked = GPUDrawMode(rawValue: 8)
    /// The texture is sampled at the fragment's target pixel times the texture coordinate (one over the texture's size).
    static let sampledAtTargetPixel = GPUDrawMode(rawValue: 16)
    /// Cut to the rounded rectangle in the shape fields, anti-aliased.
    static let roundedClip = GPUDrawMode(rawValue: 32)
}

/// Where an offscreen group shows when composited, in the layer coordinates current when it began.
struct GPUGroupClip {
    /// The quad the group is composited through.
    var rect: CGRect
    /// The rectangle whose rounded corners cut the group, when `cornerRadius` is above zero.
    var roundedRect: CGRect
    var cornerRadius: CGFloat
    var maskedCorners: CACornerMask
    /// The image whose alpha multiplies the group, and its frame.
    var mask: (image: CGImage, frame: CGRect)?
}

/// How a texture is sampled when drawn smaller than its size.
enum GPUSamplerFilter {
    /// Bilinear from the full-size image.
    case linear
    /// Bilinear within and linear between mip levels.
    case trilinear
}

/// Consecutive vertices drawn with the same textures, sampler and scissor.
struct GPUBatch {
    var texture: GPUTexture?
    var mask: GPUTexture?
    var filter: GPUSamplerFilter
    /// In target pixels; nil draws everywhere.
    var scissor: GPUPixelRect?
    var firstVertex: Int
    var vertexCount: Int
}

struct GPUPixelRect: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// One render pass: into the screen (`target` nil) or a texture, cleared to transparent first.
struct GPUPass {
    var target: GPUTexture?
    /// The pixels the pass clears and draws into; nil for the whole target. The rest of the target is undefined afterwards.
    var area: GPUPixelRect?
    var batches: [GPUBatch] = []
}

/// Everything one frame draws: the vertices of every batch, and the passes in the order they run, the screen's last.
struct GPUFrame {
    var vertices: [GPUVertex] = []
    var passes: [GPUPass] = []
}

/// A GPU device the renderer draws with: Metal on Apple, Vulkan elsewhere (and on Apple through MoltenVK).
///
/// Uploads and mipmap generation are queued and run at the start of the next frame, so they may be called at any time on the
/// main actor. Textures are kept alive by the frames that use them.
@MainActor
protocol GPUDevice: AnyObject {
    var maxTextureSize: Int { get }

    /// A sampled texture with `pixels` (rows of `bytesPerRow`) when given; with `isRenderTarget` it can be drawn into too.
    func makeTexture(
        width: Int, height: Int, format: GPUTextureFormat, mipmapped: Bool, isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?, bytesPerRow: Int
    ) -> GPUTexture?

    /// Replaces the texture's full-size pixels, and its mip levels after them.
    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int)

    /// A mipmapped texture with `texture`'s pixels, copied on the GPU.
    func mipmappedCopy(of texture: GPUTexture) -> GPUTexture?

    /// The texture's pixels as R, G, B, A bytes, top row first. Waits for the GPU.
    func readPixels(of texture: GPUTexture) -> [UInt8]?

    /// Waits for the GPU and frees what was released since the last frame, which otherwise waits for the next one.
    func freeReleasedResources()

    /// The screen's size in pixels, from its drawable; nil while there is nothing to draw into.
    var screenPixelSize: (width: Int, height: Int)? { get }

    /// Runs the frame's uploads and passes and presents the screen. False when the screen could not be drawn (no surface yet,
    /// or a lost one): the caller draws the frame again later.
    func draw(_ frame: GPUFrame) -> Bool
}
