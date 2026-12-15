#if os(Android)
internal import GPUCoreVulkan

/// The decoder's images as frames to draw, imported by a `VideoFrameImporter` one at a time, or copied from it.
@MainActor
final class VideoFrameTextures {
    /// The newest imported or copied frame, until a pass draws it or a newer frame replaces it.
    var undrawnFrame: VideoFrame?
    /// Whether an image is being imported. No newer image is taken meanwhile, so the next import takes the newest.
    private(set) var importIsPending = false
    private var importer: VideoFrameImporter?

    /// Imports the newest image of `reader`, and has the layer tree drawn again once the import has given a frame.
    func startImport(from reader: VideoImageReader, color: VideoColor, converter: VideoFrameConverter) {
        let importer = importer.flatMap { $0.reader === reader ? $0 : nil }
            ?? VideoFrameImporter(reader: reader, context: converter.device.context)
        self.importer = importer
        importIsPending = true
        let samplers = converter.samplers
        Task { [weak self] in
            let result = await importer.importNewestImage(color: color, samplers: samplers)
            self?.finishImport(with: result, from: reader, color: color, converter: converter)
        }
    }

    private func finishImport(
        with result: sending VideoFrameImporter.Import,
        from reader: VideoImageReader,
        color: VideoColor,
        converter: VideoFrameConverter
    ) {
        importIsPending = false
        switch result {
        case .frame(let frame):
            undrawnFrame = frame
        case .needsSampler(let format):
            if converter.pipeline(for: format) != nil {
                startImport(from: reader, color: color, converter: converter)
            }

            return
        case .noImage:
            return
        case .failed:
            break
        }

        // Draws the new frame, and takes an image that came during the import.
        CALayer.layerTreeIsDirty = true
    }
}
#endif
