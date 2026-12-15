#if os(Android)
import CAndroidMedia

/// A decoded YUV 4:2:0 picture copied from a decoder's output buffer.
struct VideoPlanes: Sendable {
    let layout: Layout
    /// The planes packed back to back, each copied a row at a time: the luma, then the chroma pairs where the decoder
    /// interleaves chroma, else Cb and then Cr.
    let pixels: [UInt8]

    /// Where a decoder's output buffer holds the image and each of its planes, from the decoder's output format.
    struct Layout: Sendable {
        let width: Int
        let height: Int
        /// The visible part of the `width` x `height` image.
        let picture: CropRect
        let luma: PlaneLayout
        let cb: PlaneLayout
        let cr: PlaneLayout

        var chromaWidth: Int { width / 2 }
        var chromaHeight: Int { height / 2 }

        /// Whether interleaved chroma pairs hold Cr first, as NV21 does.
        var crIsFirst: Bool { cr.offset < cb.offset }

        /// The first chroma plane, when Cb and Cr alternate in one plane, whichever comes first.
        var interleavedChroma: PlaneLayout? {
            guard cb.pixelStride == 2, cr.pixelStride == 2, cb.rowStride == cr.rowStride else {
                return nil
            }

            let first = cb.offset < cr.offset ? cb : cr
            let second = cb.offset < cr.offset ? cr : cb
            return second.offset == first.offset + 1
                ? PlaneLayout(offset: first.offset, rowStride: first.rowStride, pixelStride: 1)
                : nil
        }

        /// Nil unless the format describes an 8-bit YUV 4:2:0 buffer of even size, as 4:2:0 textures need.
        init?(of format: OpaquePointer) {
            guard
                let width = mediaFormatInteger(format, MediaFormatKey.width),
                let height = mediaFormatInteger(format, MediaFormatKey.height),
                width.isMultiple(of: 2),
                height.isMultiple(of: 2),
                let planes = Self.planes(describedBy: format, width: width, height: height)
            else {
                return nil
            }

            self.width = width
            self.height = height
            (luma, cb, cr) = planes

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
        private static func planes(
            describedBy format: OpaquePointer,
            width: Int,
            height: Int
        ) -> (PlaneLayout, PlaneLayout, PlaneLayout)? {
            var data: UnsafeMutableRawPointer?
            var size = 0
            if AMediaFormat_getBuffer(format, MediaFormatKey.imageData, &data, &size), let data {
                return planes(ofMediaImage: UnsafeRawBufferPointer(start: data, count: size))
            }

            let stride = mediaFormatInteger(format, MediaFormatKey.stride) ?? width
            let sliceHeight = mediaFormatInteger(format, MediaFormatKey.sliceHeight) ?? height
            let chromaStart = stride * sliceHeight
            let luma = PlaneLayout(offset: 0, rowStride: stride, pixelStride: 1)
            switch mediaFormatInteger(format, MediaFormatKey.colorFormat) {
            case ColorFormat.semiPlanar:
                return (
                    luma,
                    PlaneLayout(offset: chromaStart, rowStride: stride, pixelStride: 2),
                    PlaneLayout(offset: chromaStart + 1, rowStride: stride, pixelStride: 2)
                )
            case ColorFormat.planar:
                let chromaStride = stride / 2
                let crStart = chromaStart + chromaStride * (sliceHeight / 2)
                return (
                    luma,
                    PlaneLayout(offset: chromaStart, rowStride: chromaStride, pixelStride: 1),
                    PlaneLayout(offset: crStart, rowStride: chromaStride, pixelStride: 1)
                )
            default:
                return nil
            }
        }

        /// The planes of an 8-bit YUV 4:2:0 `MediaImage2`, as frameworks/native's `media/hardware/VideoAPI.h` lays it
        /// out.
        private static func planes(
            ofMediaImage image: UnsafeRawBufferPointer
        ) -> (PlaneLayout, PlaneLayout, PlaneLayout)? {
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

            func subsampling(ofPlane index: Int) -> (horizontal: UInt32, vertical: UInt32) {
                let start = planeStart + index * planeSize
                return (
                    image.loadUnaligned(fromByteOffset: start + 12, as: UInt32.self),
                    image.loadUnaligned(fromByteOffset: start + 16, as: UInt32.self)
                )
            }

            guard
                subsampling(ofPlane: 0) == (1, 1),
                subsampling(ofPlane: 1) == (2, 2),
                subsampling(ofPlane: 2) == (2, 2)
            else {
                return nil
            }

            func plane(_ index: Int) -> PlaneLayout {
                let start = planeStart + index * planeSize
                return PlaneLayout(
                    offset: Int(image.loadUnaligned(fromByteOffset: start, as: UInt32.self)),
                    rowStride: Int(image.loadUnaligned(fromByteOffset: start + 8, as: Int32.self)),
                    pixelStride: Int(image.loadUnaligned(fromByteOffset: start + 4, as: Int32.self))
                )
            }

            return (plane(0), plane(1), plane(2))
        }
    }

    struct PlaneLayout: Sendable {
        let offset: Int
        let rowStride: Int
        let pixelStride: Int
    }

    /// The planes of the decoder's output buffer `index`, whose data starts `byteOffset` bytes in, copied into the
    /// storage of `pixels`.
    init?(output index: Int, of codec: OpaquePointer, byteOffset: Int, layout: Layout, reusing pixels: [UInt8] = []) {
        var capacity = 0
        guard
            let buffer = AMediaCodec_getOutputBuffer(codec, index, &capacity),
            byteOffset >= 0,
            byteOffset <= capacity
        else {
            return nil
        }

        let data = UnsafeBufferPointer(start: buffer + byteOffset, count: capacity - byteOffset)
        self.init(copying: data, layout: layout, reusing: pixels)
    }

    /// The planes of `buffer`, laid out as `layout` says, copied into the storage of `pixels`. Nil when `buffer` has
    /// fewer bytes than the layout needs.
    init?(copying buffer: UnsafeBufferPointer<UInt8>, layout: Layout, reusing pixels: [UInt8] = []) {
        let chromaWidth = layout.chromaWidth
        let chromaHeight = layout.chromaHeight
        let lumaPlane = Plane(buffer: buffer, layout: layout.luma)
        let cbPlane = Plane(buffer: buffer, layout: layout.cb)
        let crPlane = Plane(buffer: buffer, layout: layout.cr)
        guard
            layout.width > 0,
            layout.height > 0,
            layout.luma.pixelStride == 1,
            lumaPlane.holds(width: layout.width, height: layout.height),
            cbPlane.holds(width: chromaWidth, height: chromaHeight),
            crPlane.holds(width: chromaWidth, height: chromaHeight)
        else {
            return nil
        }

        self.layout = layout
        var pixels = pixels
        pixels.removeAll(keepingCapacity: true)
        pixels.reserveCapacity(layout.width * layout.height + 2 * chromaWidth * chromaHeight)
        lumaPlane.append(width: layout.width, height: layout.height, to: &pixels)
        if let interleaved = layout.interleavedChroma {
            Plane(buffer: buffer, layout: interleaved).append(width: chromaWidth * 2, height: chromaHeight, to: &pixels)
        } else {
            cbPlane.append(width: chromaWidth, height: chromaHeight, to: &pixels)
            crPlane.append(width: chromaWidth, height: chromaHeight, to: &pixels)
        }

        self.pixels = pixels
    }
}

/// The `MediaCodecInfo.CodecCapabilities` color formats of raw video buffers.
enum ColorFormat {
    /// `COLOR_FormatYUV420Flexible`, which every video decoder gives as buffers.
    static let flexibleYUV: Int32 = 0x7F42_0888
    /// `COLOR_FormatYUV420Planar`, I420.
    static let planar = 19
    /// `COLOR_FormatYUV420SemiPlanar`, NV12.
    static let semiPlanar = 21
}

/// One plane of a decoder's output buffer, valid while the buffer is.
private struct Plane {
    let buffer: UnsafeBufferPointer<UInt8>
    let layout: VideoPlanes.PlaneLayout

    /// Whether the buffer has a byte for every pixel of a `width` x `height` plane.
    func holds(width: Int, height: Int) -> Bool {
        layout.offset >= 0 && layout.rowStride > 0 && layout.pixelStride > 0
            && layout.offset + (height - 1) * layout.rowStride + (width - 1) * layout.pixelStride < buffer.count
    }

    /// Appends the plane's `width` x `height` pixels, packed. Rows are copied whole where the pixels are adjacent.
    func append(width: Int, height: Int, to pixels: inout [UInt8]) {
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
    }
}
#endif
