#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan
import CAndroidMedia

extension AVPlayerLayer {
    /// Has `renderer`'s frame draw the decoder's newest frame into the next texture, if no frame has drawn it.
    ///
    /// Returns that texture, which the frame's layer passes can show. Nil when there is no image to draw.
    /// An image stays undrawn until a frame's pass draws it, so a frame that is never drawn doesn't lose it.
    func takeLatestFrame(into renderer: GPURenderer) -> VulkanTexture? {
        // The decoder may have reported images while an import was pending.
        takeNewestFrame()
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

    /// Takes the decoder's newest copied frame, or starts importing its newest image, unless an import is pending.
    func takeNewestFrame() {
        guard
            !frameTextures.importIsPending,
            let playback = player?.playback,
            let converter = videoFrameConverter()
        else {
            return
        }

        if let planes = playback.takeCopiedFrame() {
            frameTextures.undrawnFrame = converter.frame(uploading: planes, color: playback.videoColor)
            CALayer.layerTreeIsDirty = true
        } else if let imageReader = playback.imageReader {
            frameTextures.startImport(from: imageReader, color: playback.videoColor, converter: converter)
        }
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
#endif
