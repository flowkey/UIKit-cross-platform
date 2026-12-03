internal import ThorVGCpp

private let thorVGInitialization: Void = tvgInit()

extension UIImage {
    // The textures go with the GL context, so a new context starts an empty cache.
    private static var rasterisedSVGs: (contextGeneration: UInt64, images: [String: CGImage]) = (0, [:])

    static func rasterisedSVG(atPath path: String, scale: CGFloat) -> CGImage? {
        if rasterisedSVGs.contextGeneration != UIScreen.contextGeneration {
            rasterisedSVGs = (UIScreen.contextGeneration, [:])
        }
        let key = "\(path)@\(scale)"
        if let image = rasterisedSVGs.images[key] { return image }
        guard let data = Data._fromPathCrossPlatform(path), let image = rasterise(svgData: data, scale: scale) else { return nil }
        rasterisedSVGs.images[key] = image
        return image
    }

    private static func rasterise(svgData data: Data, scale: CGFloat) -> CGImage? {
        _ = thorVGInitialization
        guard let picture = tvg.Picture.gen() else { return nil }
        refPicture(picture)
        defer { unrefPicture(picture) }

        let loaded = data.withUnsafeBytes {
            picture.load($0.baseAddress?.assumingMemoryBound(to: CChar.self), UInt32($0.count), "svg", nil, true) == tvg.Result.Success
        }
        guard loaded else { return nil }

        var width: Float = 0
        var height: Float = 0
        _ = picture.getSize(&width, &height)
        let pixelWidth = max(1, Int((CGFloat(width) * scale).rounded()))
        let pixelHeight = max(1, Int((CGFloat(height) * scale).rounded()))
        _ = picture.setSize(Float(pixelWidth), Float(pixelHeight))

        guard let canvas = tvg.SwCanvas.gen(.Default) else { return nil }
        defer { tvgCanvasDestroy(canvas) }

        var pixels = [UInt32](repeating: 0, count: pixelWidth * pixelHeight)
        return pixels.withUnsafeMutableBufferPointer { buffer in
            _ = canvas.target(buffer.baseAddress!, UInt32(pixelWidth), UInt32(pixelWidth), UInt32(pixelHeight), .ABGR8888)
            _ = canvas.add(toPaint(picture), Optional<tvg.Paint>.none)
            _ = canvas.draw(true)
            _ = canvas.sync()
            return buffer.withMemoryRebound(to: UInt8.self) { bytes in
                CGImage.premultipliedRGBA(bytes.baseAddress!, width: pixelWidth, height: pixelHeight)
            }
        }
    }
}
