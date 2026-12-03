#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan
import CAndroidMedia

extension AVPlayerLayer {
    /// Has `renderer`'s frame draw the decoder's newest image into the next texture, if no frame has drawn it yet.
    ///
    /// Returns that texture, which the frame's layer passes can show. Nil when there is no image to draw.
    /// An image stays undrawn until a frame's pass draws it, so a frame that is never drawn doesn't lose it.
    func takeLatestFrame(into renderer: GPURenderer) -> VulkanTexture? {
        guard let imageReader = player?.playback?.imageReader, let converter = videoFrameConverter() else {
            return nil
        }

        var newestImage: OpaquePointer?
        if AImageReader_acquireLatestImage(imageReader.reader, &newestImage) == AMEDIA_OK, let newestImage {
            undrawnImage = AcquiredImage(image: newestImage, reader: imageReader)
        }

        guard let ownedImage = undrawnImage else {
            return nil
        }

        let image = ownedImage.image

        var buffer: OpaquePointer?
        var width: Int32 = 0
        var height: Int32 = 0
        guard
            AImage_getHardwareBuffer(image, &buffer) == AMEDIA_OK,
            let buffer,
            AImage_getWidth(image, &width) == AMEDIA_OK,
            AImage_getHeight(image, &height) == AMEDIA_OK,
            width > 0,
            height > 0
        else {
            return nil
        }

        let crop = pictureCrop(of: image, width: width, height: height)
        let pictureWidth = Int(crop.right - crop.left)
        let pictureHeight = Int(crop.bottom - crop.top)
        let color = player?.playback?.videoColor ?? .init()
        guard
            let format = converter.format(of: buffer, color: color, pictureHeight: pictureHeight),
            let pipeline = converter.pipeline(for: format)
        else {
            return nil
        }

        let frame = frameTexture(
            of: buffer,
            width: Int(width),
            height: Int(height),
            converter: converter,
            pipeline: pipeline
        )

        let target = nextTarget(width: pictureWidth, height: pictureHeight, device: converter.device)
        guard let frame, let target else {
            return nil
        }

        let textureCrop = SIMD4<Float>(
            Float(crop.left) / Float(width),
            Float(crop.top) / Float(height),
            Float(pictureWidth) / Float(width),
            Float(pictureHeight) / Float(height)
        )

        // A frame that is never drawn drops its passes, so the target becomes the shown one only once its pass runs.
        renderer.frame.externalPasses.append { [weak self] in
            withExtendedLifetime(ownedImage) {
                converter.draw(frame, crop: textureCrop, into: target, with: pipeline)
            }

            guard let self else {
                return
            }

            if undrawnImage === ownedImage {
                undrawnImage = nil
            }

            if targets.isEmpty {
                return
            }

            nextTargetIndex = (nextTargetIndex + 1) % targets.count
            shownTarget = target
        }

        return target
    }

    /// The layer's converter, made on the screen's device the first time a frame is shown.
    private func videoFrameConverter() -> VideoFrameConverter? {
        if converter == nil, let device = GPU.device {
            converter = VideoFrameConverter(device: device)
        }

        return converter
    }

    /// The picture in `image`, or all of it when the decoder reports no crop that fits.
    private func pictureCrop(of image: OpaquePointer, width: Int32, height: Int32) -> CropRect {
        var crop = AImageCropRect()
        let hasCrop = AImage_getCropRect(image, &crop) == AMEDIA_OK
        let decoderCrop = CropRect(left: crop.left, top: crop.top, right: crop.right, bottom: crop.bottom)
        return CropRect.picture(croppedTo: hasCrop ? decoderCrop : nil, width: width, height: height)
    }

    /// `buffer` as a texture sampled through `pipeline`, kept for the next time the decoder hands the buffer out.
    private func frameTexture(
        of buffer: OpaquePointer,
        width: Int,
        height: Int,
        converter: VideoFrameConverter,
        pipeline: VideoFrameConverter.Pipeline
    ) -> VideoFrameTexture? {
        if let wrapped = wrappedBuffers[buffer], wrapped.format == pipeline.format {
            return wrapped
        }

        let texture = converter.device.makeTexture(
            hardwareBuffer: buffer,
            width: width,
            height: height,
            sampler: pipeline.sampler
        )

        guard let texture else {
            return nil
        }

        // A decoder cycles a few dozen buffers. More than this means it has made others, and the old ones go.
        if wrappedBuffers.count >= 64 {
            wrappedBuffers.removeAll()
        }

        let frame = VideoFrameTexture(texture: texture, buffer: buffer, format: pipeline.format)
        wrappedBuffers[buffer] = frame
        return frame
    }

    /// The texture the next frame is drawn into, all made again when the picture's size changes.
    private func nextTarget(width: Int, height: Int, device: VulkanDevice) -> VulkanTexture? {
        let pictureSizeChanged = targets.first.map { $0.width != width || $0.height != height } ?? true
        if pictureSizeChanged {
            let descriptor = GPUTextureDescriptor(
                width: width,
                height: height,
                format: .bgra8Unorm,
                isMipmapped: false,
                sampleCount: 1,
                usage: [.sampled, .renderTarget]
            )

            targets = (0 ..< 3).compactMap { _ in device.makeTexture(descriptor) }
            nextTargetIndex = 0
        }

        return targets.isEmpty ? nil : targets[nextTargetIndex]
    }
}

/// An image taken from the decoder's reader, given back when the last reference goes.
final class AcquiredImage {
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
#endif
