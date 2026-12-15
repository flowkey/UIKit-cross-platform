#if os(Android)
import CAndroidMedia
import Dispatch
import Synchronization
import Testing
@testable import UIKit

@MainActor
struct PlaybackStopTests {
    /// A video decoder that takes no input after a seek's flush is replaced by a new one from the track's format.
    ///
    /// The player stops while it is made, and the demuxing thread ends and lets go of the extractor. The format is the
    /// player's own copy, so the decoder is still made from it.
    @Test func aStopDuringASeekKeepsTheTrackFormats() async throws {
        let probe = SeekProbe()
        // The test keeps no reference to the source, so it goes with the extractor.
        let playback = MediaPlayback(
            source: try testMediaSource(named: "video.mp4", onRelease: { probe.sourceReleased.signal() }),
            makeDecoder: { probe.makeDecoder(format: $0, window: $1) }
        )

        probe.playback.withLock { $0 = playback }
        playback.seek(to: 2_500_000, tolerance: 0)
        #expect(await wait(seconds: 10, until: { probe.seekDecoderIsMade.load(ordering: .acquiring) }))
        let extractorWasReleased = probe.extractorWasReleased.load(ordering: .acquiring)
        let seekDecoderHasCodec = probe.seekDecoderHasCodec.load(ordering: .acquiring)
        #expect(extractorWasReleased)
        #expect(seekDecoderHasCodec)
    }
}

private final class SeekProbe: Sendable {
    let playback = Mutex<MediaPlayback?>(nil)
    let sourceReleased = DispatchSemaphore(value: 0)
    let extractorWasReleased = Atomic(false)
    let seekDecoderIsMade = Atomic(false)
    let seekDecoderHasCodec = Atomic(false)
    private let videoDecoderCount = Atomic(0)

    /// Stops the player when the seek replaces its video decoder, and waits a second for the demuxer to let go of the
    /// extractor before making the decoder.
    func makeDecoder(format: OpaquePointer, window: OpaquePointer?) -> MediaPlayback.Decoder? {
        defer {
            if window != nil, videoDecoderCount.load(ordering: .relaxed) == 2 {
                seekDecoderIsMade.store(true, ordering: .releasing)
            }
        }

        let isVideo = window != nil
        let videoDecoderNumber = isVideo ? videoDecoderCount.add(1, ordering: .relaxed).newValue : 0
        if videoDecoderNumber == 1 {
            // A stopped codec takes no input, as a Nokia X20's took none after a flush.
            let decoder = MediaPlayback.Decoder(format: format, window: window)
            if let decoder {
                _ = AMediaCodec_stop(decoder.codec)
            }

            return decoder
        }

        if videoDecoderNumber == 2 {
            playback.withLock { $0?.stop() }
            let isReleased = sourceReleased.wait(timeout: .now() + 1) == .success
            extractorWasReleased.store(isReleased, ordering: .releasing)
            let decoder = MediaPlayback.Decoder(format: format, window: window)
            seekDecoderHasCodec.store(decoder != nil, ordering: .releasing)
            return decoder
        }

        return MediaPlayback.Decoder(format: format, window: window)
    }
}
#endif
