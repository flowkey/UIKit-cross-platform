#if os(Android)
import CAndroidMedia
import Dispatch
internal import GPUCoreVulkan

/// An image the decoder rendered, its hardware buffer imported as a texture.
///
/// Keep it until the GPU has finished with its texture. Every import and every destruction of an imported texture runs
/// on `queue`, and a texture is destroyed before its image goes back to the decoder, which hands the buffer out again
/// only after that. Drivers that import hardware buffers through MediaTek's `libgpu_aux` crash in imports and
/// destructions that overlap on several threads, or that import a buffer while an earlier import of it lives. A similar
/// crash in an import: https://github.com/flutter/flutter/issues/176779
final class VideoFrame: @unchecked Sendable {
    static let queue = DispatchQueue(label: "VideoFrame imports")

    unowned let texture: VulkanTexture
    let pipeline: VideoFrameConverter.Pipeline
    /// The picture's origin and size in texture coordinates.
    let crop: SIMD4<Float>
    let pictureWidth: Int
    let pictureHeight: Int
    private let imported: ImportedImage

    private init(
        imported: ImportedImage,
        texture: VulkanTexture,
        pipeline: VideoFrameConverter.Pipeline,
        picture: CropRect,
        width: Int32,
        height: Int32
    ) {
        self.imported = imported
        self.texture = texture
        self.pipeline = pipeline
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
        let imported = imported
        Self.queue.async { imported.destroyTexture() }
    }

    /// What importing an image gave.
    enum Import {
        case frame(VideoFrame)
        /// The image's buffer has `format`, for which `pipeline` was not made.
        case needsPipeline(VulkanHardwareBufferFormat)
        case failed
    }

    /// `image` imported with `pipeline`, when that is for the format of its buffer. Runs on `queue`.
    static func importing(
        _ image: AcquiredImage,
        color: VideoColor,
        pipeline: VideoFrameConverter.Pipeline?,
        device: VulkanDevice
    ) -> Import {
        dispatchPrecondition(condition: .onQueue(queue))

        var buffer: OpaquePointer?
        var width: Int32 = 0
        var height: Int32 = 0
        guard
            AImage_getHardwareBuffer(image.image, &buffer) == AMEDIA_OK,
            let buffer,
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

        let format = VideoFrameConverter.format(
            of: buffer,
            color: color,
            pictureHeight: Int(picture.bottom - picture.top),
            context: device.context
        )

        guard let format else {
            return .failed
        }

        guard let pipeline, pipeline.format == format else {
            return .needsPipeline(format)
        }

        let texture = device.makeTexture(
            hardwareBuffer: buffer,
            width: Int(width),
            height: Int(height),
            sampler: pipeline.sampler
        )

        guard let texture else {
            return .failed
        }

        let imported = ImportedImage(texture: texture, image: image)
        return .frame(
            VideoFrame(
                imported: imported,
                texture: texture,
                pipeline: pipeline,
                picture: picture,
                width: width,
                height: height
            )
        )
    }
}

/// A frame's texture and image, which outlive the frame until `queue` has destroyed the texture.
private final class ImportedImage: @unchecked Sendable {
    private var texture: VulkanTexture?
    private let image: AcquiredImage

    init(texture: VulkanTexture, image: AcquiredImage) {
        self.texture = texture
        self.image = image
    }

    func destroyTexture() {
        dispatchPrecondition(condition: .onQueue(VideoFrame.queue))

        weak var destroyedTexture = texture
        texture = nil
        assert(destroyedTexture == nil, "a GPU frame still holds a video frame's texture after the video frame is gone")
    }
}
#endif
