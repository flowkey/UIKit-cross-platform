#if os(Android)
import CAndroidMedia
internal import GPUCoreVulkan

/// Takes the decoder's images from `reader` and imports their hardware buffers as textures, which it owns and destroys.
///
/// Drivers that import hardware buffers through MediaTek's `libgpu_aux` crash when imports and destructions overlap on
/// several threads, or when a buffer is imported while an earlier import of it lives. A similar crash in an import:
/// https://github.com/flutter/flutter/issues/176779
///
/// So every import and destruction runs in this actor, and an imported texture never leaves it: a frame samples a
/// borrowed texture instead. The import is destroyed before its image goes back to the decoder, which hands the buffer
/// out again only after that.
actor VideoFrameImporter {
    nonisolated let reader: VideoImageReader
    private let context: VulkanContext
    private var imports: [VideoFrame.ID: ImportedImage] = [:]
    private var lastID = 0
    /// An image taken while no sampler fit its format, imported before any newer one.
    private var imageAwaitingSampler: AcquiredImage?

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

        var buffer: OpaquePointer?
        var width: Int32 = 0
        var height: Int32 = 0
        guard
            AImage_getHardwareBuffer(image.image, &buffer) == AMEDIA_OK,
            let buffer,
            AImage_getWidth(image.image, &width) == AMEDIA_OK,
            AImage_getHeight(image.image, &height) == AMEDIA_OK,
            width > 0,
            height > 0,
            let properties = VulkanHardwareBufferProperties(of: buffer, context: context)
        else {
            return .failed
        }

        var crop = AImageCropRect()
        let hasCrop = AImage_getCropRect(image.image, &crop) == AMEDIA_OK
        let decoderCrop = CropRect(left: crop.left, top: crop.top, right: crop.right, bottom: crop.bottom)
        let picture = CropRect.picture(croppedTo: hasCrop ? decoderCrop : nil, width: width, height: height)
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
                texture: borrowedTexture,
                sampler: sampler,
                picture: picture,
                width: width,
                height: height,
                importID: (self, id)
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
        guard AImageReader_acquireLatestImage(reader.reader, &newestImage) == AMEDIA_OK, let newestImage else {
            return nil
        }

        return AcquiredImage(image: newestImage, reader: reader)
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

/// A decoded image for frames to draw, through a texture borrowed from its import or planes uploaded to a texture.
///
/// The GPU may sample an imported texture until every frame that drew it has finished, so the frame is kept that long,
/// and its import is released only once the frame is gone.
final class VideoFrame {
    struct ID: Hashable, Sendable {
        let value: Int
    }

    let texture: VulkanTexture
    let sampler: VulkanSampler
    /// The picture's origin and size in texture coordinates.
    let crop: SIMD4<Float>
    let pictureWidth: Int
    let pictureHeight: Int
    /// The import to release once the frame is gone, or nil for uploaded planes.
    private let importID: (importer: VideoFrameImporter, id: ID)?

    init(
        texture: VulkanTexture,
        sampler: VulkanSampler,
        picture: CropRect,
        width: Int32,
        height: Int32,
        importID: (importer: VideoFrameImporter, id: ID)? = nil
    ) {
        self.importID = importID
        self.texture = texture
        self.sampler = sampler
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
        guard let (importer, id) = importID else {
            return
        }

        Task {
            await importer.release(id)
        }
    }
}
#endif
