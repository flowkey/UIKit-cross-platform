internal import ThorVGCpp

private let thorVGInitialization: Void = tvgInit()

extension UIImage {
    convenience init?(svgData data: Data) {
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
        let scale = UIScreen.main.scale
        let pixelWidth = max(1, Int((CGFloat(width) * scale).rounded()))
        let pixelHeight = max(1, Int((CGFloat(height) * scale).rounded()))
        _ = picture.setSize(Float(pixelWidth), Float(pixelHeight))

        guard let canvas = tvg.SwCanvas.gen(.Default) else { return nil }
        defer { tvgCanvasDestroy(canvas) }

        var pixels = [UInt32](repeating: 0, count: pixelWidth * pixelHeight)
        let image: CGImage? = pixels.withUnsafeMutableBufferPointer { buffer in
            _ = canvas.target(buffer.baseAddress!, UInt32(pixelWidth), UInt32(pixelWidth), UInt32(pixelHeight), .ABGR8888)
            _ = canvas.add(toPaint(picture), Optional<tvg.Paint>.none)
            _ = canvas.draw(true)
            _ = canvas.sync()
            return buffer.withMemoryRebound(to: UInt8.self) { bytes in
                CGImage.premultipliedRGBA(bytes.baseAddress!, width: pixelWidth, height: pixelHeight)
            }
        }
        guard let image else { return nil }
        self.init(cgImage: image, scale: scale)
    }
}
