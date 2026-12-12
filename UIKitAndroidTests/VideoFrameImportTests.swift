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
    /// With MediaTek's `libgpu_aux`, playback crashes about when a buffer is imported while an earlier import lives.
    @Test func aDriverWithMediaTekAuxImportsNoBufferWhoseEarlierImportLives() async throws {
        let library = try emptyFile(named: "libgpu_aux.so")
        defer { unlink(library) }

        let reuse = VideoFrameTextures.reuseBeforeAnyCheck(mediaTekAuxPaths: [library])
        let imports = try await importFrames(reuse: reuse)
        #expect(imports.reachedEnd)
        #expect(imports.ofRecurringBuffers > 0)
        #expect(imports.ofBuffersStillImported == 0)
        #expect(!imports.importWasPending)
    }

    @Test func aDriverWithoutMediaTekAuxChecksReuse() {
        #expect(VideoFrameTextures.reuseBeforeAnyCheck(mediaTekAuxPaths: ["/nonexistent/libgpu_aux.so"]) == nil)
    }

    /// Decodes with the software decoder, as the tests running in parallel can take all of a device's hardware ones.
    private func importFrames(reuse: Bool?) async throws -> Imports {
        let savedReuse = VideoFrameTextures.reusedBuffersShowNewPictures
        VideoFrameTextures.reusedBuffersShowNewPictures = reuse
        defer { VideoFrameTextures.reusedBuffersShowNewPictures = savedReuse }
        let savedImportsOnMainActor = VideoFrameTextures.importsOnMainActor
        VideoFrameTextures.importsOnMainActor = reuse == false
        defer { VideoFrameTextures.importsOnMainActor = savedImportsOnMainActor }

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
        var imageIsAwaited = false
        var undrawnImage: AcquiredImage?
        let deadline = DispatchTime.now() + 10
        while !imports.reachedEnd, DispatchTime.now() < deadline {
            inputEnded = inputEnded || feed(codec, from: extractor)
            // A newer image would replace an import before it is drawn, so the next comes once the last is drawn.
            if undrawnImage == nil, !imageIsAwaited {
                switch renderNextOutput(of: codec) {
                case .nothing: break
                case .frame: imageIsAwaited = true
                case .end: imports.reachedEnd = true
                }
            }

            try await Task.sleep(nanoseconds: 16_000_000)
            var newestImage: OpaquePointer?
            if
                !textures.importIsPending,
                AImageReader_acquireLatestImage(reader.reader, &newestImage) == AMEDIA_OK,
                let newestImage
            {
                undrawnImage = AcquiredImage(image: newestImage, reader: reader)
                imageIsAwaited = false
                textures.imageWasTaken()
            }

            guard
                let image = undrawnImage,
                let buffer = buffer(of: image),
                let format = converter.format(of: buffer, color: VideoColor(), pictureHeight: height),
                let pipeline = converter.pipeline(for: format)
            else {
                continue
            }

            // Unless reused textures are known to show new pictures, `texture(of:)` imports any image it isn't yet.
            if VideoFrameTextures.reusedBuffersShowNewPictures != true, textures.imageImport?.image !== image {
                imports.noteStart(ofImportOf: buffer)
            }

            let textureAndKeptTexture = textures.texture(
                of: image,
                buffer: buffer,
                width: width,
                height: height,
                converter: converter,
                pipeline: pipeline
            )

            if textures.importIsPending {
                imports.importWasPending = true
            }

            guard let (frame, keptTextureToCheck) = textureAndKeptTexture else {
                continue
            }

            imports.note(frame.texture, of: buffer)
            let crop = SIMD4<Float>(0, 0, 1, 1)
            try device.beginFrame()
            converter.draw(frame, crop: crop, into: target, with: pipeline)
            textures.didDraw(
                frame,
                of: image,
                keptTextureToCheck: keptTextureToCheck,
                crop: crop,
                converter: converter,
                pipeline: pipeline
            )

            try device.endFrame()
            device.afterSubmittedFrames { withExtendedLifetime(image) {} }
            undrawnImage = nil
        }

        device.waitUntilIdle()
        return imports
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

    private func emptyFile(named name: String) throws -> String {
        let directory = getenv("TMPDIR").map { String(cString: $0) } ?? "/data/local/tmp"
        let path = "\(directory)/\(getpid())-\(name)"
        let descriptor = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
        try #require(descriptor >= 0)
        close(descriptor)
        return path
    }
}

private enum DecoderOutput {
    case nothing, frame, end
}

/// The imports of decoder buffers, and whether an earlier import of the same buffer lived when each began.
private final class Imports {
    var reachedEnd = false
    var importWasPending = false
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
        if texturesByBuffer[buffer, default: []].contains(where: { $0.texture === texture }) {
            return
        }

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
