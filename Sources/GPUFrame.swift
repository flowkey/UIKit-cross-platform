internal import GPUCore
#if os(macOS)
internal import GPUCoreMetal
#elseif os(Android)
internal import GPUCoreVulkan
#endif

/// One vertex of the layer shader.
///
/// The shape and mask rectangles are in layer coordinates.
struct GPUVertex {
    /// The position in clip space. Its `w` carries the layer's perspective.
    var position: SIMD4<Float>
    /// The point in layer coordinates that shapes and masks are evaluated at in `xy`, and texture coordinates in `zw`.
    ///
    /// A shadow has no texture, so its `z` is the corner radius of its hole.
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
    /// x, y, width, height of the rounded rectangle cut out of a shadow, zero for none.
    var holeRect: SIMD4<Float>

    static let stride = MemoryLayout<GPUVertex>.stride
}

/// What the layer shader draws for a vertex, in `GPUVertex.shape.w`.
///
/// The shader reads the kind from the low two bits and the options from the bits above.
struct GPUDrawMode {
    var kind: GPUDrawKind
    var options: GPUDrawOptions

    var rawValue: Int { kind.rawValue | options.rawValue }
}

/// The shape the layer shader draws, one at a time.
enum GPUDrawKind: Int {
    case solid, textured, roundedRect, shadow
}

/// How the layer shader changes a vertex's color, any number at once.
struct GPUDrawOptions: OptionSet {
    let rawValue: Int

    /// The texture holds premultiplied colors.
    static let premultipliedTexture = GPUDrawOptions(rawValue: 4)
    /// Multiplied by the mask texture's alpha.
    static let masked = GPUDrawOptions(rawValue: 8)
    /// The texture is sampled at the fragment's target pixel times the texture coordinate, which is one over its size.
    static let sampledAtTargetPixel = GPUDrawOptions(rawValue: 16)
    /// Cut to the rounded rectangle in the shape fields, anti-aliased.
    static let roundedClip = GPUDrawOptions(rawValue: 32)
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
    var texture: GPUPlatformDevice.Texture?
    var mask: GPUPlatformDevice.Texture?
    var filter: GPUSamplerFilter
    /// In target pixels; nil draws everywhere.
    var scissor: GPUPixelRectangle?
    var firstVertex: Int
    var vertexCount: Int
}

/// One render pass into the screen, when `target` is nil, or into a texture.
///
/// The target is cleared to transparent first.
struct GPUPass {
    var target: GPUPlatformDevice.Texture?
    /// The pixels the pass clears and draws into, or nil for the whole target.
    ///
    /// The rest of the target is undefined afterwards.
    var area: GPUPixelRectangle?
    var batches: [GPUBatch]
}

/// Everything one frame draws.
struct GPUFrame {
    /// The vertices of every batch.
    var vertices: [GPUVertex] = []
    /// The passes in the order they run, the screen's last.
    var passes: [GPUPass] = []
    /// Passes into textures that `passes` sample, drawn with pipelines of their own before them.
    ///
    /// They run even when the screen has no drawable, so the textures they draw are never skipped. What they capture is
    /// kept until the GPU has finished the frame.
    var externalPasses: [@MainActor () -> Void] = []
}
