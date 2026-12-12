#if os(Android)
import Android
internal import GPUCore
internal import GPUCoreVulkan

/// The decoder's buffers as textures, reused each time the decoder hands a buffer out again once a check has shown
/// that reused textures show the new picture.
///
/// Reuse is checked rather than assumed because the Samsung Galaxy A54 (SM-A546E, Mali-G68, driver r38p1, Android 13)
/// keeps the picture a buffer held when it was imported, so a reused texture shows a frame from up to a second earlier.
/// Until a check settles reuse, and where it finds that, each image is imported and shown instead, off the main actor,
/// because an import takes about 4 ms there. Where `importsOnMainActor`, each image is imported on it instead. Devices
/// whose reused textures show new pictures, such as the Galaxy M51 and Tab A7, reuse them once a check has seen that.
@MainActor
final class VideoFrameTextures {
    var wrappedBuffers: [OpaquePointer: VideoFrameTexture] = [:]
    /// Whether a buffer's kept texture shows what the decoder wrote since. Nil until a check settles it.
    ///
    /// It depends on the GPU's driver, so one check settles it for every player.
    static var reusedBuffersShowNewPictures: Bool? = reuseBeforeAnyCheck()
    /// Whether each image is imported on the main actor, which is where MediaTek's `libgpu_aux` imports buffers. It
    /// crashes in `vkAllocateMemory` and `vkDestroyImage` when an import on another thread overlaps the main actor
    /// destroying an earlier one.
    static var importsOnMainActor = reuseBeforeAnyCheck() == false
    /// The picture of the last check that matched, to tell whether the video has moved by the next.
    var lastCheckedPicture: [UInt8]?
    /// The pictures of a check drawn in the last frame that drew one, for a later frame to compare.
    var reuseCheckPictures: (reused: VulkanTexture, fresh: VulkanTexture)?
    var reuseCheckIsPending = false
    /// Images taken since the last check, so checks, which each wait for the GPU, stay rare.
    var imagesSinceReuseCheck = 0
    /// The image being imported, and its texture once imported, until a frame draws it.
    var imageImport: (image: AcquiredImage, frame: VideoFrameTexture?)?

    /// Whether an image is being imported off the main actor. No newer image is taken meanwhile, so each import is
    /// drawn even when the decoder makes images faster than they are imported.
    var importIsPending: Bool {
        imageImport != nil && imageImport?.frame == nil
    }

    /// The value `reusedBuffersShowNewPictures` starts with. It is false where the GPU driver imports buffers through
    /// MediaTek's `libgpu_aux`, and nil elsewhere.
    ///
    /// A check imports a buffer again while its kept texture holds an earlier import of it. On these drivers playback
    /// crashes in `libgpu_aux` about when that first happens, with a SIGSEGV in `gralloc_extra_query` during
    /// `vkAllocateMemory`. Without a check, each image is imported and shown and no texture is kept, so a buffer's
    /// earlier import is gone by the time the decoder has handed out its other buffers and hands this one out again.
    ///
    /// The app always looks for the library among the vendor libraries, so `mediaTekAuxPaths` has a default. Only
    /// tests pass other paths.
    nonisolated static func reuseBeforeAnyCheck(
        mediaTekAuxPaths: [String] = ["/vendor/lib64/libgpu_aux.so", "/vendor/lib/libgpu_aux.so"]
    ) -> Bool? {
        mediaTekAuxPaths.contains { access($0, F_OK) == 0 } ? false : nil
    }

    /// Counts an image taken from the decoder towards the next check.
    func imageWasTaken() {
        imagesSinceReuseCheck += 1
    }

    /// `image`'s buffer as a texture sampled through `pipeline`, and the buffer's kept texture when a check compares
    /// them. Nil while the image is being imported, or when it can't be.
    ///
    /// Until a check settles reuse, each image is imported and shown, and the first texture of each buffer is kept for
    /// checks against later imports of the buffer.
    func texture(
        of image: AcquiredImage,
        buffer: OpaquePointer,
        width: Int,
        height: Int,
        converter: VideoFrameConverter,
        pipeline: VideoFrameConverter.Pipeline
    ) -> (frame: VideoFrameTexture, keptTextureToCheck: VideoFrameTexture?)? {
        let wrapped = wrappedBuffers[buffer].flatMap { $0.format == pipeline.format ? $0 : nil }
        if Self.reusedBuffersShowNewPictures == true {
            if let wrapped {
                return (wrapped, nil)
            }

            let frame = Self.importFrame(
                of: buffer,
                width: width,
                height: height,
                device: converter.device,
                pipeline: pipeline
            )

            guard let frame else {
                return nil
            }

            keep(frame, of: buffer)
            return (frame, nil)
        }

        guard let imageImport, imageImport.image === image else {
            if Self.importsOnMainActor {
                let frame = Self.importFrame(
                    of: buffer,
                    width: width,
                    height: height,
                    device: converter.device,
                    pipeline: pipeline
                )

                self.imageImport = frame.map { (image, $0) }
                return frame.map { ($0, nil) }
            }

            importOffMainActor(
                image,
                buffer: buffer,
                width: width,
                height: height,
                converter: converter,
                pipeline: pipeline
            )

            return nil
        }

        guard let frame = imageImport.frame else {
            return nil
        }

        if Self.reusedBuffersShowNewPictures == false {
            return (frame, nil)
        }

        guard let wrapped else {
            keep(frame, of: buffer)
            return (frame, nil)
        }

        let imagesBetweenReuseChecks = 12
        let reuseCheckIsDue = !reuseCheckIsPending && imagesSinceReuseCheck >= imagesBetweenReuseChecks
        return (frame, reuseCheckIsDue && wrapped !== frame ? wrapped : nil)
    }

    private func keep(_ frame: VideoFrameTexture, of buffer: OpaquePointer) {
        // A decoder cycles a few dozen buffers. More than this means it has made others, and the old ones go.
        if wrappedBuffers.count >= 64 {
            wrappedBuffers.removeAll()
        }

        wrappedBuffers[buffer] = frame
    }

    /// Follows up a frame's pass that drew `frame`, `image`'s texture: compares a check drawn in an earlier frame, and
    /// draws a check of `keptTextureToCheck` against `frame`.
    func didDraw(
        _ frame: VideoFrameTexture,
        of image: AcquiredImage,
        keptTextureToCheck: VideoFrameTexture?,
        crop: SIMD4<Float>,
        converter: VideoFrameConverter,
        pipeline: VideoFrameConverter.Pipeline
    ) {
        if let reuseCheckPictures {
            self.reuseCheckPictures = nil
            compareWhenDrawn(reuseCheckPictures, device: converter.device)
        }

        if let keptTextureToCheck {
            drawReuseCheck(of: keptTextureToCheck, against: frame, crop: crop, converter: converter, pipeline: pipeline)
        }

        if imageImport?.image === image {
            imageImport = nil
        }
    }

    /// Imports `image`'s buffer off the main actor, and has the layer tree drawn again once it is in.
    ///
    /// A failed import is forgotten, so the next frame tries the decoder's newest image.
    private func importOffMainActor(
        _ image: AcquiredImage,
        buffer: OpaquePointer,
        width: Int,
        height: Int,
        converter: VideoFrameConverter,
        pipeline: VideoFrameConverter.Pipeline
    ) {
        imageImport = (image, nil)
        let device = converter.device
        Task { [weak self] in
            let frame = await Task.detached {
                // The image holds the buffer, which the import doesn't acquire until it succeeds.
                withExtendedLifetime(image) {
                    Self.importFrame(of: buffer, width: width, height: height, device: device, pipeline: pipeline)
                }
            }.value

            guard let self, imageImport?.image === image else {
                return
            }

            imageImport = frame.map { (image, $0) }
            CALayer.layerTreeIsDirty = true
        }
    }

    /// `buffer` as a texture. Other threads may call this while frames are drawn. It reads only the device's context.
    private nonisolated static func importFrame(
        of buffer: OpaquePointer,
        width: Int,
        height: Int,
        device: VulkanDevice,
        pipeline: VideoFrameConverter.Pipeline
    ) -> VideoFrameTexture? {
        device.makeTexture(hardwareBuffer: buffer, width: width, height: height, sampler: pipeline.sampler)
            .map { VideoFrameTexture(texture: $0, buffer: buffer, format: pipeline.format) }
    }
}
#endif
