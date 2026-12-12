#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan
import CAndroidMedia

extension AVPlayerLayer {
    /// Has `renderer`'s frame draw the decoder's newest imported image into the next texture, if no frame has drawn it.
    ///
    /// Returns that texture, which the frame's layer passes can show. Nil when there is no image to draw.
    /// An image stays undrawn until a frame's pass draws it, so a frame that is never drawn doesn't lose it.
    func takeLatestFrame(into renderer: GPURenderer) -> VulkanTexture? {
        // The decoder may have reported images while an import was pending.
        importNewestImage()
        guard
            let converter,
            let frame = frameTextures.undrawnFrame,
            let target = nextTarget(width: frame.pictureWidth, height: frame.pictureHeight, device: converter.device)
        else {
            return nil
        }

        // A frame that is never drawn drops its passes, so the target becomes the shown one only once its pass runs.
        renderer.frame.externalPasses.append { [weak self] in
            converter.draw(frame, into: target)
            guard let self else {
                return
            }

            if frameTextures.undrawnFrame === frame {
                frameTextures.undrawnFrame = nil
            }

            if targets.isEmpty {
                return
            }

            nextTargetIndex = (nextTargetIndex + 1) % targets.count
            shownTarget = target
        }

        return target
    }

    /// Starts importing the decoder's newest image, unless an import is pending or there is no new image.
    ///
    /// Returns whether an import is pending, which draws the layer tree again once it finishes.
    @discardableResult
    func importNewestImage() -> Bool {
        guard
            !frameTextures.importIsPending,
            let playback = player?.playback,
            let imageReader = playback.imageReader,
            let converter = videoFrameConverter()
        else {
            return frameTextures.importIsPending
        }

        var newestImage: OpaquePointer?
        guard AImageReader_acquireLatestImage(imageReader.reader, &newestImage) == AMEDIA_OK, let newestImage else {
            return false
        }

        let image = AcquiredImage(image: newestImage, reader: imageReader)
        frameTextures.startImport(of: image, color: playback.videoColor, converter: converter)
        return true
    }

    /// The layer's converter, made on the screen's device the first time a frame is shown.
    private func videoFrameConverter() -> VideoFrameConverter? {
        if converter == nil, let device = GPU.device {
            converter = VideoFrameConverter(device: device)
        }

        return converter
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
final class AcquiredImage: @unchecked Sendable {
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
