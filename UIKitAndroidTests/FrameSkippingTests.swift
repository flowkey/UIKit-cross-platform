#if os(Android)
import Android
import CAndroidMedia
import Testing
@testable import UIKit

struct FrameSkippingTests {
    /// The demuxer's H.264 samples show which B-frames no frame refers to.
    @Test func theDemuxerFindsTheBFramesNothingRefersTo() throws {
        let source = try testMediaSource(named: "video-b-frames.mp4", onRelease: {})
        let extractor = try #require(MediaExtractor(source: source))
        let videoTrack = try #require(extractor.tracks.first(where: { $0.isVideo }))
        _ = AMediaExtractor_selectTrack(extractor.extractor, videoTrack.index)

        var disposableCount = 0
        var sampleCount = 0
        while AMediaExtractor_getSampleTrackIndex(extractor.extractor) >= 0 {
            let size = max(Int(AMediaExtractor_getSampleSize(extractor.extractor)), 0)
            let bytes = [UInt8](unsafeUninitializedCapacity: size, initializingWith: { buffer, count in
                count = max(0, AMediaExtractor_readSampleData(extractor.extractor, buffer.baseAddress, size))
            })

            disposableCount += isDisposableH264Sample(bytes) ? 1 : 0
            sampleCount += 1
            _ = AMediaExtractor_advance(extractor.extractor)
        }

        // Each group of three B-frames has one the other two refer to.
        #expect(sampleCount == 90)
        #expect(disposableCount >= 40)
    }

    /// A seek drops the frames before its target that nothing refers to instead of decoding them.
    @Test func aSeekSkipsTheFramesBeforeItsTargetNothingRefersTo() throws {
        let decoder = try anyDecoder()
        var decoding = MediaPlayback.DecodingState(
            durationMicroseconds: 0,
            videoFormat: nil,
            imageReader: nil,
            video: decoder,
            audio: nil
        )

        decoding.videoSeekTarget = (900_000, 0)
        decoding.videoPackets = [
            packet(at: 100_000, isDisposable: true),
            packet(at: 200_000, isDisposable: true),
            packet(at: 300_000, isDisposable: false),
            packet(at: 400_000, isDisposable: true),
        ]

        #expect(decoding.skipDisposableVideoPackets() == 20)
        #expect(decoding.videoPackets.map { $0.microseconds } == [300_000, 400_000])
        #expect(decoder.decodedUpTo > 200_000)
        #expect(!decodesOn(to: 200_000, from: decoder.decodedUpTo, syncSample: nil))
    }

    /// The target itself is decoded, even when nothing refers to it.
    @Test func aSeekDecodesItsTarget() throws {
        let decoder = try anyDecoder()
        var decoding = MediaPlayback.DecodingState(
            durationMicroseconds: 0,
            videoFormat: nil,
            imageReader: nil,
            video: decoder,
            audio: nil
        )

        decoding.videoSeekTarget = (900_000, 0)
        decoding.videoPackets = [packet(at: 900_000, isDisposable: true)]

        #expect(decoding.skipDisposableVideoPackets() == 0)
        #expect(decoding.videoPackets.count == 1)
    }

    /// A decoder that takes any bytes, standing in for the video decoder whose packets are skipped.
    private func anyDecoder() throws -> MediaPlayback.Decoder {
        let format = try #require(AMediaFormat_new())
        defer { AMediaFormat_delete(format) }

        AMediaFormat_setString(format, AMEDIAFORMAT_KEY_MIME, "audio/raw")
        AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_SAMPLE_RATE, 44100)
        AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_CHANNEL_COUNT, 2)
        return try #require(MediaPlayback.Decoder(format: format, window: nil))
    }

    private func packet(at microseconds: Int64, isDisposable: Bool) -> MediaPlayback.Packet {
        let bytes = [UInt8](repeating: 0, count: 10)
        var packet = MediaPlayback.Packet(bytes: bytes, microseconds: microseconds, isEnd: false, isSync: false)
        packet.isDisposable = isDisposable
        return packet
    }
}
#endif
