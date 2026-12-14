#if os(Android)
import CAndroidMedia

/// A decoded YUV 4:2:0 picture copied from a CPU-readable image: its luma, then its chroma as Cb, Cr pairs.
struct VideoPlanes: Sendable {
    let width: Int
    let height: Int
    let chromaWidth: Int
    let chromaHeight: Int
    let luma: [UInt8]
    let chroma: [UInt8]

    /// The planes of `image`, a `YUV_420_888` image of `width` x `height`. Nil when it has fewer bytes than that.
    init?(copying image: OpaquePointer, width: Int, height: Int) {
        guard
            let lumaPlane = Plane(of: image, index: 0),
            let cbPlane = Plane(of: image, index: 1),
            let crPlane = Plane(of: image, index: 2)
        else {
            return nil
        }

        self.width = width
        self.height = height
        chromaWidth = (width + 1) / 2
        chromaHeight = (height + 1) / 2
        guard
            lumaPlane.pixelStride == 1,
            lumaPlane.holds(width: width, height: height),
            cbPlane.holds(width: chromaWidth, height: chromaHeight),
            crPlane.holds(width: chromaWidth, height: chromaHeight)
        else {
            return nil
        }

        luma = Array(unsafeUninitializedCapacity: width * height) { luma, count in
            for row in 0 ..< height {
                let source = lumaPlane.bytes[row * lumaPlane.rowStride ..< row * lumaPlane.rowStride + width]
                _ = UnsafeMutableBufferPointer(rebasing: luma[row * width ..< (row + 1) * width]).initialize(from: source)
            }

            count = width * height
        }

        let chromaWidth = chromaWidth
        let chromaHeight = chromaHeight
        chroma = Array(unsafeUninitializedCapacity: chromaWidth * chromaHeight * 2) { chroma, count in
            for row in 0 ..< chromaHeight {
                for column in 0 ..< chromaWidth {
                    let pair = (row * chromaWidth + column) * 2
                    chroma[pair] = cbPlane[column, row]
                    chroma[pair + 1] = crPlane[column, row]
                }
            }

            count = chromaWidth * chromaHeight * 2
        }
    }
}

/// One plane of a CPU-readable image, valid while the image is.
private struct Plane {
    let bytes: UnsafeBufferPointer<UInt8>
    let rowStride: Int
    let pixelStride: Int

    init?(of image: OpaquePointer, index: Int32) {
        var data: UnsafeMutablePointer<UInt8>?
        var length: Int32 = 0
        var rowStride: Int32 = 0
        var pixelStride: Int32 = 0
        guard
            AImage_getPlaneData(image, index, &data, &length) == AMEDIA_OK,
            AImage_getPlaneRowStride(image, index, &rowStride) == AMEDIA_OK,
            AImage_getPlanePixelStride(image, index, &pixelStride) == AMEDIA_OK,
            let data,
            length > 0,
            pixelStride > 0
        else {
            return nil
        }

        bytes = UnsafeBufferPointer(start: data, count: Int(length))
        self.rowStride = Int(rowStride)
        self.pixelStride = Int(pixelStride)
    }

    /// Whether the plane has a byte for every pixel of a `width` x `height` picture.
    func holds(width: Int, height: Int) -> Bool {
        (height - 1) * rowStride + (width - 1) * pixelStride < bytes.count
    }

    subscript(column: Int, row: Int) -> UInt8 {
        bytes[row * rowStride + column * pixelStride]
    }
}
#endif
