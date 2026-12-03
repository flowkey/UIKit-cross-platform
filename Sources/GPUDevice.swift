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

extension UnsafeRawBufferPointer {
    /// Whether the buffer holds `rowCount` rows that start `bytesPerRow` apart and are `packedBytesPerRow` long.
    ///
    /// Callers hand in pixels with their own sizes, and a texture upload must not read past them.
    func holdsRows(_ rowCount: Int, bytesPerRow: Int, packedBytesPerRow: Int) -> Bool {
        let (byteCount, overflowed) = bytesPerRow.multipliedReportingOverflow(by: rowCount)
        let rowsFit = !overflowed && byteCount <= count
        return rowCount >= 0 && packedBytesPerRow >= 0 && bytesPerRow >= packedBytesPerRow && rowsFit
    }
}
