#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan

extension VideoFrameTextures {
    /// Draws `reused`, imported when its buffer was handed out before, and `fresh`, imported from the same buffer now,
    /// into small textures for a later frame to compare.
    func drawReuseCheck(
        of reused: VideoFrameTexture,
        against fresh: VideoFrameTexture,
        crop: SIMD4<Float>,
        converter: VideoFrameConverter,
        pipeline: VideoFrameConverter.Pipeline
    ) {
        let device = converter.device
        let descriptor = GPUTextureDescriptor(
            width: 64,
            height: 36,
            format: .bgra8Unorm,
            isMipmapped: false,
            sampleCount: 1,
            usage: [.sampled, .renderTarget]
        )

        guard
            let reusedPicture = device.makeTexture(descriptor),
            let freshPicture = device.makeTexture(descriptor)
        else {
            return
        }

        converter.draw(reused, crop: crop, into: reusedPicture, with: pipeline)
        converter.draw(fresh, crop: crop, into: freshPicture, with: pipeline)
        reuseCheckPictures = (reusedPicture, freshPicture)
        reuseCheckIsPending = true
        imagesSinceReuseCheck = 0
    }

    /// Reads back the pictures of a check, drawn in an earlier frame, once that frame has finished, and settles reuse.
    ///
    /// An earlier frame has been submitted, so the read-back follows its draws even when it runs at once.
    func compareWhenDrawn(_ pictures: (reused: VulkanTexture, fresh: VulkanTexture), device: VulkanDevice) {
        device.afterSubmittedFrames { [weak self] in
            guard let self else {
                return
            }

            reuseCheckIsPending = false
            guard Self.reusedBuffersShowNewPictures == nil else {
                return
            }

            guard
                let reusedPixels = device.readPixels(of: pictures.reused),
                let freshPixels = device.readPixels(of: pictures.fresh)
            else {
                return
            }

            settleReuse(reusedPixels: reusedPixels, freshPixels: freshPixels)
        }
    }

    /// Settles `reusedBuffersShowNewPictures` from one check, or keeps the fresh picture for the next.
    ///
    /// Matching pictures prove reuse works only once the video has moved since the last check, since a still picture
    /// matches a stale one.
    private func settleReuse(reusedPixels: [UInt8], freshPixels: [UInt8]) {
        if picturesDiffer(reusedPixels, freshPixels) {
            Self.reusedBuffersShowNewPictures = false
            wrappedBuffers.removeAll()
            print("Video frames: a reused buffer's texture shows a stale picture, so each frame imports its buffer")
        } else if let lastCheckedPicture, picturesDiffer(lastCheckedPicture, freshPixels) {
            Self.reusedBuffersShowNewPictures = true
            self.lastCheckedPicture = nil
            imageImport = nil
            print("Video frames: a reused buffer's texture shows the new picture, so each buffer is imported once")
        } else {
            lastCheckedPicture = freshPixels
        }
    }

    /// Whether more than 1 in 200 channel values differ clearly, as where a hand moves over a still keyboard.
    private func picturesDiffer(_ pixels: [UInt8], _ otherPixels: [UInt8]) -> Bool {
        let clearlyDifferentCount = zip(pixels, otherPixels).count { abs(Int($0) - Int($1)) > 32 }
        return clearlyDifferentCount > pixels.count / 200
    }
}
#endif
