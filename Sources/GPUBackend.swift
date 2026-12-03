/// The pixel layouts a texture holds.
///
/// The one- and two-channel formats are sampled through a swizzle, like OpenGL's `GL_ALPHA` and `GL_LUMINANCE_ALPHA`.
/// Alpha reads as (0, 0, 0, a), and luminance-alpha reads as (l, l, l, a).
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
                for channel in 0 ..< 4 {
                    result[pixel * 4 + channel] = bytes[pixel * 4 + channel]
                }

            case .bgra8:
                result[pixel * 4] = bytes[pixel * 4 + 2]
                result[pixel * 4 + 1] = bytes[pixel * 4 + 1]
                result[pixel * 4 + 2] = bytes[pixel * 4]
                result[pixel * 4 + 3] = bytes[pixel * 4 + 3]

            case .luminanceAlpha8:
                for channel in 0 ..< 3 {
                    result[pixel * 4 + channel] = bytes[pixel * 2]
                }

                result[pixel * 4 + 3] = bytes[pixel * 2 + 1]

            case .alpha8:
                result[pixel * 4 + 3] = bytes[pixel]
            }
        }

        return result
    }
}

/// A texture on the GPU device.
///
/// Its storage is freed when the last reference goes, after the frames that use it have finished.
protocol GPUTexture: AnyObject {
    var width: Int { get }
    var height: Int { get }
    var format: GPUTextureFormat { get }
    var mipLevelCount: Int { get }
}

/// One vertex of the layer shader.
///
/// The shape and mask rectangles are in layer coordinates.
struct GPUVertex {
    /// The position in clip space. Its `w` carries the layer's perspective.
    var position: SIMD4<Float>
    /// The point in layer coordinates that shapes and masks are evaluated at in `xy`, and texture coordinates in `zw`.
    var localAndTexture: SIMD4<Float>
    /// Straight-alpha color.
    var color: SIMD4<Float>

    /// x, y, width, height of the rounded rectangle or shadow.
    var shapeRect: SIMD4<Float>
    /// The shape's parameters.
    ///
    /// - `x`: the corner radius
    /// - `y`: the border width of a rounded rectangle, or the blur radius of a shadow
    /// - `z`: the `CACornerMask` bits
    /// - `w`: the `GPUDrawMode` bits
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
    /// The texture holds premultiplied colors.
    static let premultipliedTexture = GPUDrawMode(rawValue: 4)
    /// Multiplied by the mask texture's alpha.
    static let masked = GPUDrawMode(rawValue: 8)
    /// The texture is sampled at the fragment's target pixel times the texture coordinate, which is one over its size.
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

/// One render pass into the screen, when `target` is nil, or into a texture.
///
/// The target is cleared to transparent first.
struct GPUPass {
    var target: GPUTexture?
    /// The pixels the pass clears and draws into, or nil for the whole target.
    ///
    /// The rest of the target is undefined afterwards.
    var area: GPUPixelRect?
    var batches: [GPUBatch] = []
}

/// Everything one frame draws.
struct GPUFrame {
    /// The vertices of every batch.
    var vertices: [GPUVertex] = []
    /// The passes in the order they run, the screen's last.
    var passes: [GPUPass] = []
}

/// A GPU device the renderer draws with: Metal on Apple, Vulkan on Android.
///
/// Uploads and mipmap generation are queued and run at the start of the next frame, so they may be called at any time
/// on the main actor. Textures are kept alive by the frames that use them.
@MainActor
protocol GPUDevice: AnyObject {
    var maxTextureSize: Int { get }

    /// A sampled texture, holding `pixels` when given.
    ///
    /// The pixels come in rows of `bytesPerRow`. With `isRenderTarget` the texture can be drawn into too.
    func makeTexture(
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipmapped: Bool,
        isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?,
        bytesPerRow: Int
    ) -> GPUTexture?

    /// Replaces the texture's full-size pixels, and its mip levels after them.
    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int)

    /// A mipmapped texture with `texture`'s pixels, copied on the GPU.
    func mipmappedCopy(of texture: GPUTexture) -> GPUTexture?

    /// The texture's pixels as R, G, B, A bytes, top row first. Waits for the GPU.
    func readPixels(of texture: GPUTexture) -> [UInt8]?

    /// Waits for the GPU and frees what was released since the last frame.
    ///
    /// Without this call, released resources are freed with the next frame.
    func freeReleasedResources()

    /// The screen's size in pixels, from its drawable. Nil while there is nothing to draw into.
    var screenPixelSize: (width: Int, height: Int)? { get }

    /// Runs the frame's uploads and passes and presents the screen.
    ///
    /// Returns false when the screen could not be drawn, because there is no surface yet or it was lost. The caller
    /// then draws the frame again later.
    func draw(_ frame: GPUFrame) -> Bool
}
