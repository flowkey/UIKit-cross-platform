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
    /// With MediaTek's `libgpu_aux`, playback crashes when a buffer is imported while an earlier import of it lives.
    @Test func noBufferIsImportedWhileAnEarlierImportOfItLives() async throws {
        let (imports, reachedEnd) = try await importFrames()
        #expect(reachedEnd)
        #expect(imports.ofRecurringBuffers > 0)
        #expect(imports.ofBuffersStillImported == 0)
    }

    /// Decodes with the software decoder, as the tests running in parallel can take all of a device's hardware ones.
    private func importFrames() async throws -> (Imports, reachedEnd: Bool) {
        let extractor = try #require(MediaExtractor(source: try testMediaSource(named: "video.mp4", onRelease: {})))
        let track = try #require(extractor.tracks.first(where: { $0.isVideo }))
        let width = try #require(mediaFormatInteger(track.format, AMEDIAFORMAT_KEY_WIDTH))
        let height = try #require(mediaFormatInteger(track.format, AMEDIAFORMAT_KEY_HEIGHT))
        let reader = try #require(VideoImageReader(width: width, height: height, onImage: {}))
        let codec = try #require(AMediaCodec_createCodecByName("c2.android.avc.decoder"))
        defer { AMediaCodec_delete(codec) }

        _ = AMediaExtractor_selectTrack(extractor.extractor, track.index)
        try #require(AMediaCodec_configure(codec, track.format, reader.window, nil, 0) == AMEDIA_OK)
        try #require(AMediaCodec_start(codec) == AMEDIA_OK)
        defer { _ = AMediaCodec_stop(codec) }

        let device = try #require(GPU.device)
        let converter = try #require(VideoFrameConverter(device: device))
        let target = try #require(device.makeTexture(targetDescriptor(width: width, height: height)))
        let textures = VideoFrameTextures()
        let imports = Imports()
        var inputEnded = false
        var reachedEnd = false
        var imageIsAwaited = false
        var importedBuffer: OpaquePointer?
        let deadline = DispatchTime.now() + 10
        while !reachedEnd, DispatchTime.now() < deadline {
            inputEnded = inputEnded || feed(codec, from: extractor)
            // The decoder renders the next image once the last is imported and drawn, so none is skipped.
            if !textures.importIsPending, textures.undrawnFrame == nil, !imageIsAwaited {
                switch renderNextOutput(of: codec) {
                case .nothing: break
                case .frame: imageIsAwaited = true
                case .end: reachedEnd = true
                }
            }

            try await Task.sleep(nanoseconds: 16_000_000)
            var newestImage: OpaquePointer?
            if
                !textures.importIsPending,
                textures.undrawnFrame == nil,
                AImageReader_acquireLatestImage(reader.reader, &newestImage) == AMEDIA_OK,
                let newestImage
            {
                let image = AcquiredImage(image: newestImage, reader: reader)
                importedBuffer = buffer(of: image)
                imageIsAwaited = false
                // The queue is serial, so this runs right before the import.
                if let importedBuffer {
                    VideoFrame.queue.async { imports.noteStart(ofImportOf: importedBuffer) }
                }

                textures.startImport(of: image, color: VideoColor(), converter: converter)
            }

            guard let frame = textures.undrawnFrame, let buffer = importedBuffer else {
                continue
            }

            VideoFrame.queue.sync { imports.note(frame.texture, of: buffer) }
            try device.beginFrame()
            converter.draw(frame, into: target)
            try device.endFrame()
            device.afterSubmittedFrames { withExtendedLifetime(frame) {} }
            textures.undrawnFrame = nil
        }

        device.waitUntilIdle()
        VideoFrame.queue.sync {}
        return (imports, reachedEnd)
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

    private func buffer(of image: AcquiredImage) -> OpaquePointer? {
        var buffer: OpaquePointer?
        return AImage_getHardwareBuffer(image.image, &buffer) == AMEDIA_OK ? buffer : nil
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

private enum DecoderOutput {
    case nothing, frame, end
}

/// The imports of decoder buffers, and whether an earlier import of the same buffer lived when each began.
///
/// Its counts change only on `VideoFrame.queue`.
private final class Imports: @unchecked Sendable {
    private(set) var ofRecurringBuffers = 0
    private(set) var ofBuffersStillImported = 0
    private var texturesByBuffer: [OpaquePointer: [WeakTexture]] = [:]

    func noteStart(ofImportOf buffer: OpaquePointer) {
        guard let textures = texturesByBuffer[buffer] else {
            // Held so that no other buffer takes its address, which would count as a recurring buffer.
            AHardwareBuffer_acquire(buffer)
            texturesByBuffer[buffer] = []
            return
        }

        ofRecurringBuffers += 1
        ofBuffersStillImported += textures.contains { $0.texture != nil } ? 1 : 0
    }

    func note(_ texture: VulkanTexture, of buffer: OpaquePointer) {
        texturesByBuffer[buffer, default: []].append(WeakTexture(texture: texture))
    }

    deinit {
        for buffer in texturesByBuffer.keys {
            AHardwareBuffer_release(buffer)
        }
    }
}

private struct WeakTexture {
    weak var texture: VulkanTexture?
}
#endif
