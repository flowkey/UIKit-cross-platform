#if os(Android)
import CAndroidMedia
internal import GPUCoreVulkan

/// Takes the decoder's images from `reader` and imports their hardware buffers as textures, which it owns and destroys,
/// or copies their planes where the reader's images are read on the CPU.
///
/// Every import and destruction runs in this actor, and an imported texture never leaves it: a frame samples a
/// borrowed texture instead. The import is destroyed before its image goes back to the decoder, which hands the buffer
/// out again only after that. Drivers differ in what they let overlap, and this way no driver sees a buffer imported
/// twice, or an import and a destruction at once.
actor VideoFrameImporter {
    nonisolated let reader: VideoImageReader
    private let context: VulkanContext
    private var imports: [VideoFrame.ID: ImportedImage] = [:]
    private var lastID = 0
    /// An image taken while no sampler fit its format, imported before any newer one.
    private var imageAwaitingSampler: AcquiredImage?
    /// Whether a failure to take or copy an image was logged. Only the first is, as every later frame fails alike.
    private var failureIsLogged = false

    init(reader: VideoImageReader, context: VulkanContext) {
        self.reader = reader
        self.context = context
    }

    /// What importing the decoder's newest image gave.
    enum Import {
        case frame(VideoFrame)
        /// No sampler fits the format of the image's buffer. The image waits for the next import.
        case needsSampler(VulkanHardwareBufferFormat)
        /// The decoder has no image newer than the last one taken.
        case noImage
        case failed
    }

    /// Takes the decoder's newest image and imports it, sampled with whichever of `samplers` fits its buffer's format.
    func importNewestImage(
        color: VideoColor,
        samplers: [VideoFrameConverter.Sampler]
    ) -> sending Import {
        guard let image = imageAwaitingSampler.take() ?? acquireNewestImage() else {
            return .noImage
        }

        var width: Int32 = 0
        var height: Int32 = 0
        guard
            AImage_getWidth(image.image, &width) == AMEDIA_OK,
            AImage_getHeight(image.image, &height) == AMEDIA_OK,
            width > 0,
            height > 0
        else {
            return .failed
        }

        var crop = AImageCropRect()
        let hasCrop = AImage_getCropRect(image.image, &crop) == AMEDIA_OK
        let decoderCrop = CropRect(left: crop.left, top: crop.top, right: crop.right, bottom: crop.bottom)
        let picture = CropRect.picture(croppedTo: hasCrop ? decoderCrop : nil, width: width, height: height)
        if reader.imagesAreReadOnCPU {
            guard let planes = VideoPlanes(copying: image.image, width: Int(width), height: Int(height)) else {
                var format: Int32 = 0
                _ = AImage_getFormat(image.image, &format)
                logFirstFailure("the planes of a \(width)x\(height) image of format \(format) couldn't be copied")
                return .failed
            }

            let pixels = VideoFrame.Pixels.planes(planes, color: color)
            return .frame(VideoFrame(pixels: pixels, picture: picture, width: width, height: height))
        }

        var buffer: OpaquePointer?
        guard
            AImage_getHardwareBuffer(image.image, &buffer) == AMEDIA_OK,
            let buffer,
            let properties = VulkanHardwareBufferProperties(of: buffer, context: context)
        else {
            return .failed
        }

        let format = VideoFrameConverter.format(
            of: buffer,
            properties: properties,
            color: color,
            pictureHeight: Int(picture.bottom - picture.top)
        )

        guard let format else {
            return .failed
        }

        guard let sampler = samplers.first(where: { $0.format == format })?.sampler else {
            imageAwaitingSampler = image
            return .needsSampler(format)
        }

        let texture = context.makeTexture(
            hardwareBuffer: buffer,
            properties: properties,
            width: Int(width),
            height: Int(height),
            sampler: sampler
        )

        guard let texture, let borrowedTexture = texture.borrowed() else {
            return .failed
        }

        lastID += 1
        let id = VideoFrame.ID(value: lastID)
        imports[id] = ImportedImage(texture: texture, image: image)
        return .frame(
            VideoFrame(
                pixels: .imported(borrowedTexture, sampler: sampler, release: (self, id)),
                picture: picture,
                width: width,
                height: height
            )
        )
    }

    /// Destroys the import of frame `id`, then gives its image back to the decoder.
    func release(_ id: VideoFrame.ID) {
        imports[id] = nil
    }

    /// The imports whose frames have not been released.
    var importCount: Int {
        imports.count
    }

    private func acquireNewestImage() -> AcquiredImage? {
        var newestImage: OpaquePointer?
        let status = AImageReader_acquireLatestImage(reader.reader, &newestImage)
        guard status == AMEDIA_OK, let newestImage else {
            if status != AMEDIA_IMGREADER_NO_BUFFER_AVAILABLE {
                logFirstFailure("taking an image failed with status \(status.rawValue)")
            }

            return nil
        }

        return AcquiredImage(image: newestImage, reader: reader)
    }

    private func logFirstFailure(_ message: String) {
        if !failureIsLogged {
            failureIsLogged = true
            print("Video frames: \(message)")
        }
    }
}

/// An image taken from the decoder's reader, given back when the last reference goes.
private final class AcquiredImage {
    let image: OpaquePointer
    /// Kept so the reader outlives its image.
    private let reader: VideoImageReader

    init(image: OpaquePointer, reader: VideoImageReader) {
        self.image = image
        self.reader = reader
    }

    deinit {
        AImage_delete(image)
    }
}

/// An imported texture and the image whose buffer it imported.
private final class ImportedImage {
    private var texture: VulkanTexture?
    private var image: AcquiredImage?

    init(texture: VulkanTexture, image: AcquiredImage) {
        self.texture = texture
        self.image = image
    }

    deinit {
        // The import goes first, as the decoder may hand the buffer out again once the image is back.
        texture = nil
        image = nil
    }
}

/// A decoded image for frames to draw, through a texture borrowed from its import, or from planes the CPU copied.
///
/// The GPU may sample an imported texture until every frame that drew it has finished, so the frame is kept that
/// long, and its import is released only once the frame is gone.
final class VideoFrame {
    struct ID: Hashable, Sendable {
        let value: Int
    }

    enum Pixels {
        /// A texture borrowed from an import, sampled through `sampler`, which converts the decoder's YCbCr. The
        /// import is released once the frame is gone.
        case imported(VulkanTexture, sampler: VulkanSampler, release: (importer: VideoFrameImporter, id: ID))
        /// Planes copied from an image the CPU read, in the decoder's `color`.
        case planes(VideoPlanes, color: VideoColor)
    }

    let pixels: Pixels
    /// The picture's origin and size in texture coordinates.
    let crop: SIMD4<Float>
    let pictureWidth: Int
    let pictureHeight: Int

    fileprivate init(
        pixels: Pixels,
        picture: CropRect,
        width: Int32,
        height: Int32
    ) {
        self.pixels = pixels
        pictureWidth = Int(picture.right - picture.left)
        pictureHeight = Int(picture.bottom - picture.top)
        crop = SIMD4<Float>(
            Float(picture.left) / Float(width),
            Float(picture.top) / Float(height),
            Float(pictureWidth) / Float(width),
            Float(pictureHeight) / Float(height)
        )
    }

    deinit {
        guard case .imported(_, _, let (importer, id)) = pixels else {
            return
        }

        Task {
            await importer.release(id)
        }
    }
}
#endif
