#if os(Android)
import Dispatch
internal import GPUCoreVulkan

/// The decoder's images as frames to draw, imported on `VideoFrame.queue` one at a time.
@MainActor
final class VideoFrameTextures {
    /// The newest imported frame, until a pass draws it or a newer frame replaces it.
    var undrawnFrame: VideoFrame?
    /// Whether an image is being imported. No newer image is taken meanwhile, so the next import takes the newest.
    private(set) var importIsPending = false
    /// The pipeline of the last import, for the next image, whose buffer almost always has the same format.
    private var pipeline: VideoFrameConverter.Pipeline?

    /// Imports `image` on the queue, and has the layer tree drawn again once the import has finished.
    func startImport(of image: AcquiredImage, color: VideoColor, converter: VideoFrameConverter) {
        importIsPending = true
        let pipeline = pipeline
        let device = converter.device
        VideoFrame.queue.async { [weak self] in
            let result = VideoFrame.importing(image, color: color, pipeline: pipeline, device: device)
            Task { @MainActor in
                self?.finishImport(of: image, with: result, color: color, converter: converter)
            }
        }
    }

    private func finishImport(
        of image: AcquiredImage,
        with result: VideoFrame.Import,
        color: VideoColor,
        converter: VideoFrameConverter
    ) {
        importIsPending = false
        switch result {
        case .frame(let frame):
            undrawnFrame = frame
        case .needsPipeline(let format):
            if let newPipeline = converter.pipeline(for: format) {
                pipeline = newPipeline
                startImport(of: image, color: color, converter: converter)
                return
            }
        case .failed:
            break
        }

        // Draws the new frame, and takes an image that came during the import.
        CALayer.layerTreeIsDirty = true
    }
}
#endif
