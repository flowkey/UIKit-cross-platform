#if os(Android)
import CAndroidMedia

/// A decoded YUV 4:2:0 picture copied from a decoder's output buffer.
struct VideoPlanes: Sendable {
    let width: Int
    let height: Int
    let chromaWidth: Int
    let chromaHeight: Int
    /// The visible part of the `width` x `height` image.
    let picture: CropRect
    let luma: [UInt8]
    let chroma: Chroma

    /// The chroma as the decoder laid it out, so each plane is copied a row at a time.
    enum Chroma: Sendable {
        /// Cb, Cr pairs, as NV12 holds them.
        case interleaved([UInt8])
        /// Cb, then Cr, each a plane of its own, as I420 holds them.
        case planar(cb: [UInt8], cr: [UInt8])
    }

    /// Where a decoder's output buffer holds the image and each of its planes, from the decoder's output format.
    struct Layout: Sendable {
        let width: Int
        let height: Int
        let picture: CropRect
        /// Luma, Cb and Cr.
        let planes: [PlaneLayout]

        /// Nil unless the format describes an 8-bit YUV 4:2:0 buffer.
        init?(of format: OpaquePointer) {
            guard
                let width = mediaFormatInteger(format, MediaFormatKey.width),
                let height = mediaFormatInteger(format, MediaFormatKey.height),
                let planes = Self.planes(describedBy: format, width: width, height: height)
            else {
                return nil
            }

            self.width = width
            self.height = height
            self.planes = planes

            // The format's crop is inclusive.
            var left: Int32 = 0
            var top: Int32 = 0
            var right: Int32 = 0
            var bottom: Int32 = 0
            let hasCrop = AMediaFormat_getRect(format, MediaFormatKey.crop, &left, &top, &right, &bottom)
            let crop = CropRect(left: left, top: top, right: right + 1, bottom: bottom + 1)
            picture = CropRect.picture(croppedTo: hasCrop ? crop : nil, width: Int32(width), height: Int32(height))
        }

        /// The planes `MediaImage2` describes in the format's image data, or the planes of a planar or semi-planar
        /// color format with the format's stride and slice height.
        private static func planes(describedBy format: OpaquePointer, width: Int, height: Int) -> [PlaneLayout]? {
            var data: UnsafeMutableRawPointer?
            var size = 0
            if AMediaFormat_getBuffer(format, MediaFormatKey.imageData, &data, &size), let data {
                return planes(ofMediaImage: UnsafeRawBufferPointer(start: data, count: size))
            }

            let stride = mediaFormatInteger(format, MediaFormatKey.stride) ?? width
            let sliceHeight = mediaFormatInteger(format, MediaFormatKey.sliceHeight) ?? height
            let chromaStart = stride * sliceHeight
            switch mediaFormatInteger(format, MediaFormatKey.colorFormat) {
            case semiPlanarColorFormat:
                return [
                    PlaneLayout(offset: 0, rowStride: stride, pixelStride: 1),
                    PlaneLayout(offset: chromaStart, rowStride: stride, pixelStride: 2),
                    PlaneLayout(offset: chromaStart + 1, rowStride: stride, pixelStride: 2),
                ]
            case planarColorFormat:
                let chromaStride = stride / 2
                let crStart = chromaStart + chromaStride * (sliceHeight / 2)
                return [
                    PlaneLayout(offset: 0, rowStride: stride, pixelStride: 1),
                    PlaneLayout(offset: chromaStart, rowStride: chromaStride, pixelStride: 1),
                    PlaneLayout(offset: crStart, rowStride: chromaStride, pixelStride: 1),
                ]
            default:
                return nil
            }
        }

        /// The planes of an 8-bit YUV `MediaImage2`, as frameworks/native's `media/hardware/VideoAPI.h` lays it out.
        private static func planes(ofMediaImage image: UnsafeRawBufferPointer) -> [PlaneLayout]? {
            let planeStart = 24
            let planeSize = 20
            guard image.count >= planeStart + 3 * planeSize else {
                return nil
            }

            let yuvType: UInt32 = 1
            let type = image.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            let planeCount = image.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
            let bitDepth = image.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
            guard type == yuvType, planeCount == 3, bitDepth == 8 else {
                return nil
            }

            return (0 ..< 3).map { plane in
                let start = planeStart + plane * planeSize
                return PlaneLayout(
                    offset: Int(image.loadUnaligned(fromByteOffset: start, as: UInt32.self)),
                    rowStride: Int(image.loadUnaligned(fromByteOffset: start + 8, as: Int32.self)),
                    pixelStride: Int(image.loadUnaligned(fromByteOffset: start + 4, as: Int32.self))
                )
            }
        }
    }

    struct PlaneLayout: Sendable {
        let offset: Int
        let rowStride: Int
        let pixelStride: Int
    }

    /// The planes of `buffer`, a decoder's output laid out as `layout` says. Nil when it has fewer bytes than that.
    init?(copying buffer: UnsafeBufferPointer<UInt8>, layout: Layout) {
        width = layout.width
        height = layout.height
        chromaWidth = (width + 1) / 2
        chromaHeight = (height + 1) / 2
        picture = layout.picture

        let lumaPlane = Plane(of: buffer, layout: layout.planes[0])
        let cbPlane = Plane(of: buffer, layout: layout.planes[1])
        let crPlane = Plane(of: buffer, layout: layout.planes[2])
        guard
            width > 0,
            height > 0,
            lumaPlane.layout.pixelStride == 1,
            lumaPlane.holds(width: width, height: height),
            cbPlane.holds(width: chromaWidth, height: chromaHeight),
            crPlane.holds(width: chromaWidth, height: chromaHeight)
        else {
            return nil
        }

        luma = lumaPlane.copy(width: width, height: height)
        let cb = cbPlane.layout
        let cr = crPlane.layout
        let isInterleavedInCbCrOrder = cb.pixelStride == 2 && cr.pixelStride == 2 && cr.offset == cb.offset + 1
            && cr.rowStride == cb.rowStride
        if isInterleavedInCbCrOrder {
            let pairsLayout = PlaneLayout(
                offset: cbPlane.layout.offset,
                rowStride: cbPlane.layout.rowStride,
                pixelStride: 1
            )

            let pairs = Plane(of: buffer, layout: pairsLayout)
            chroma = .interleaved(pairs.copy(width: chromaWidth * 2, height: chromaHeight))
        } else {
            chroma = .planar(
                cb: cbPlane.copy(width: chromaWidth, height: chromaHeight),
                cr: crPlane.copy(width: chromaWidth, height: chromaHeight)
            )
        }
    }
}

/// `MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Planar`, I420.
private let planarColorFormat = 19
/// `MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar`, NV12.
private let semiPlanarColorFormat = 21

/// One plane of a decoder's output buffer, valid while the buffer is.
private struct Plane {
    let buffer: UnsafeBufferPointer<UInt8>
    let layout: VideoPlanes.PlaneLayout

    init(of buffer: UnsafeBufferPointer<UInt8>, layout: VideoPlanes.PlaneLayout) {
        self.buffer = buffer
        self.layout = layout
    }

    /// Whether the buffer has a byte for every pixel of a `width` x `height` plane.
    func holds(width: Int, height: Int) -> Bool {
        layout.offset >= 0 && layout.rowStride > 0 && layout.pixelStride > 0
            && layout.offset + (height - 1) * layout.rowStride + (width - 1) * layout.pixelStride < buffer.count
    }

    /// The plane's `width` x `height` pixels, packed. Rows are copied whole where the pixels are adjacent.
    func copy(width: Int, height: Int) -> [UInt8] {
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for row in 0 ..< height {
            let rowStart = layout.offset + row * layout.rowStride
            if layout.pixelStride == 1 {
                pixels.append(contentsOf: buffer[rowStart ..< rowStart + width])
            } else {
                for column in 0 ..< width {
                    pixels.append(buffer[rowStart + column * layout.pixelStride])
                }
            }
        }

        return pixels
    }
}
#endif
