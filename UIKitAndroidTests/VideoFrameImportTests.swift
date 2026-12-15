#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import GPUCore
import GPUCoreVulkan
import Testing
@testable import UIKit

@MainActor
@Suite(.serialized)
struct VideoFrameImportTests {
    /// The decoder hands out a buffer again only once its image is back, which is only once its import is released.
    /// Were imports not released, the decoder would run out of the reader's few buffers before the end.
    @Test func everyImportIsReleasedOnceItsFramesHaveFinished() async throws {
        let clip = try await importFrames(imagesAreReadOnCPU: false)
        #expect(clip.reachedEnd)
        #expect(clip.frameCount > 6)
        #expect(clip.copiedFrameCount == 0)

        let deadline = DispatchTime.now() + 2
        while await clip.importer.importCount > 0, DispatchTime.now() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        #expect(await clip.importer.importCount == 0)
    }

    /// Images the CPU reads are copied rather than imported, and go back to the decoder at once.
    @Test func copiedFramesReachTheEndWithoutImports() async throws {
        let clip = try await importFrames(imagesAreReadOnCPU: true)
        #expect(clip.reachedEnd)
        #expect(clip.frameCount > 6)
        #expect(clip.copiedFrameCount == clip.frameCount)
        #expect(await clip.importer.importCount == 0)
    }

    /// Converting copied planes gives the picture the sampler's conversion of an import gives.
    @Test func copiedPlanesShowTheImportedPicture() async throws {
        let importedFrames = try await importFrames(imagesAreReadOnCPU: false)
        let copiedFrames = try await importFrames(imagesAreReadOnCPU: true)
        let imported = try #require(importedFrames.firstPicture)
        let copied = try #require(copiedFrames.firstPicture)
        #expect(imported.count == copied.count)

        let difference = zip(imported, copied).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        #expect(difference / imported.count < 3)
    }

    /// Decodes with the software decoder, as the tests running in parallel can take all of a device's hardware ones.
    ///
    /// Also returns the RGBA pixels the first frame was drawn as.
    private func importFrames(imagesAreReadOnCPU: Bool) async throws -> DecodedClip {
        let extractor = try #require(MediaExtractor(source: try testMediaSource(named: "video.mp4", onRelease: {})))
        let track = try #require(extractor.tracks.first(where: { $0.isVideo }))
        let videoFormat = try #require(extractor.format(of: track))
        let width = try #require(videoFormat.withFormat { mediaFormatInteger($0, MediaFormatKey.width) })
        let height = try #require(videoFormat.withFormat { mediaFormatInteger($0, MediaFormatKey.height) })
        let reader = try #require(
            VideoImageReader(
                width: width,
                height: height,
                imagesAreReadOnCPU: imagesAreReadOnCPU,
                onImage: { @Sendable in }
            )
        )
        let codec = try #require(AMediaCodec_createCodecByName("c2.android.avc.decoder"))
        defer { AMediaCodec_delete(codec) }

        _ = AMediaExtractor_selectTrack(extractor.extractor, track.index)
        if imagesAreReadOnCPU {
            videoFormat.withFormat {
                AMediaFormat_setInt32($0, MediaFormatKey.colorFormat, VideoImageReader.flexibleYUVColorFormat)
            }
        }

        try #require(videoFormat.withFormat { AMediaCodec_configure(codec, $0, reader.window, nil, 0) } == AMEDIA_OK)
        try #require(AMediaCodec_start(codec) == AMEDIA_OK)
        defer { _ = AMediaCodec_stop(codec) }

        let device = try #require(GPU.device)
        let converter = try #require(VideoFrameConverter(device: device))
        let target = try #require(device.makeTexture(targetDescriptor(width: width, height: height)))
        let importer = VideoFrameImporter(reader: reader, context: device.context)
        var frameCount = 0
        var copiedFrameCount = 0
        var inputEnded = false
        var reachedEnd = false
        var imageIsAwaited = false
        var firstPicture: [UInt8]?
        let deadline = DispatchTime.now() + 10
        while !reachedEnd, DispatchTime.now() < deadline {
            inputEnded = inputEnded || feed(codec, from: extractor)
            // The decoder renders the next image once the last is imported and drawn, so none is skipped.
            if !imageIsAwaited {
                switch renderNextOutput(of: codec) {
                case .nothing: break
                case .frame: imageIsAwaited = true
                case .end: reachedEnd = true
                }
            }

            try await Task.sleep(nanoseconds: 16_000_000)
            switch await importer.importNewestImage(color: VideoColor(), samplers: converter.samplers) {
            case .frame(let frame):
                imageIsAwaited = false
                frameCount += 1
                if case .planes = frame.pixels {
                    copiedFrameCount += 1
                }

                try device.beginFrame()
                converter.draw(frame, into: target)
                try device.endFrame()
                device.afterSubmittedFrames { withExtendedLifetime(frame) {} }
                if firstPicture == nil {
                    device.waitUntilIdle()
                    firstPicture = device.readPixels(of: target)
                }
            case .needsSampler(let format):
                _ = try #require(converter.pipeline(for: format))
            case .noImage, .failed:
                break
            }
        }

        device.waitUntilIdle()
        return DecodedClip(
            importer: importer,
            frameCount: frameCount,
            copiedFrameCount: copiedFrameCount,
            reachedEnd: reachedEnd,
            firstPicture: firstPicture
        )
    }

    private func feed(_ codec: OpaquePointer, from extractor: MediaExtractor) -> Bool {
        let inputIndex = AMediaCodec_dequeueInputBuffer(codec, 0)
        var capacity = 0
        guard inputIndex >= 0, let input = AMediaCodec_getInputBuffer(codec, Int(inputIndex), &capacity) else {
            return false
        }

        let byteCount = AMediaExtractor_readSampleData(extractor.extractor, input, capacity)
        if byteCount < 0 {
            let end = UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM)
            _ = AMediaCodec_queueInputBuffer(codec, Int(inputIndex), 0, 0, 0, end)
            return true
        }

        let microseconds = UInt64(clamping: AMediaExtractor_getSampleTime(extractor.extractor))
        _ = AMediaCodec_queueInputBuffer(codec, Int(inputIndex), 0, Int(byteCount), microseconds, 0)
        _ = AMediaExtractor_advance(extractor.extractor)
        return false
    }

    private func renderNextOutput(of codec: OpaquePointer) -> DecoderOutput {
        var bufferInfo = AMediaCodecBufferInfo()
        let outputIndex = AMediaCodec_dequeueOutputBuffer(codec, &bufferInfo, 0)
        guard outputIndex >= 0 else {
            return .nothing
        }

        let isEnd = bufferInfo.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0
        _ = AMediaCodec_releaseOutputBuffer(codec, Int(outputIndex), !isEnd)
        return isEnd ? .end : .frame
    }

    private func targetDescriptor(width: Int, height: Int) -> GPUTextureDescriptor {
        GPUTextureDescriptor(
            width: width,
            height: height,
            format: .bgra8Unorm,
            isMipmapped: false,
            sampleCount: 1,
            usage: [.sampled, .renderTarget]
        )
    }
}

private struct DecodedClip {
    let importer: VideoFrameImporter
    let frameCount: Int
    /// The frames whose planes were copied rather than imported.
    let copiedFrameCount: Int
    let reachedEnd: Bool
    let firstPicture: [UInt8]?
}

private enum DecoderOutput {
    case nothing, frame, end
}
#endif
