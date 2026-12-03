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
    /// The player stops while it is made, and the demuxing thread ends. The format must outlive the decoder being made.
    @Test func aStopDuringASeekKeepsTheTrackFormats() async throws {
        let probe = SeekProbe()
        // The test keeps no reference to the source, so it goes with the extractor.
        let playback = MediaPlayback(
            source: try testMediaSource(named: "video.mp4", onRelease: { probe.sourceReleased.signal() }),
            makeDecoder: { probe.makeDecoder(format: $0, window: $1) }
        )

        probe.playback.withLock { $0 = playback }
        var firstFrameIsShown = false
        playback.onFrame = { firstFrameIsShown = true }
        #expect(await wait(seconds: 10, until: { firstFrameIsShown }))

        probe.stopFirstVideoCodec()
        playback.seek(to: 2_500_000, tolerance: 0)
        #expect(await wait(seconds: 10, until: { probe.seekDecoderIsMade.load(ordering: .acquiring) }))
        let extractorWasReleased = probe.extractorWasReleased.load(ordering: .acquiring)
        #expect(!extractorWasReleased)
    }
}

private final class SeekProbe: Sendable {
    let playback = Mutex<MediaPlayback?>(nil)
    let sourceReleased = DispatchSemaphore(value: 0)
    let extractorWasReleased = Atomic(false)
    let seekDecoderIsMade = Atomic(false)
    private let videoDecoderCount = Atomic(0)
    /// The first video decoder's codec, until the seek's flush.
    private let firstVideoCodec = Mutex<OpaquePointer?>(nil)

    /// Stops the first video decoder's codec, which then takes no input.
    func stopFirstVideoCodec() {
        firstVideoCodec.withLock { codec in
            if let codec {
                _ = AMediaCodec_stop(codec)
            }

            codec = nil
        }
    }

    /// Stops the player when the seek replaces its video decoder, and waits a second for the demuxer to let go.
    func makeDecoder(format: OpaquePointer, window: OpaquePointer?) -> MediaPlayback.Decoder? {
        defer {
            if window != nil, videoDecoderCount.load(ordering: .relaxed) == 2 {
                seekDecoderIsMade.store(true, ordering: .releasing)
            }
        }

        let isVideo = window != nil
        let videoDecoderNumber = isVideo ? videoDecoderCount.add(1, ordering: .relaxed).newValue : 0
        if videoDecoderNumber == 1 {
            let decoder = MediaPlayback.Decoder(format: format, window: window)
            firstVideoCodec.withLock { $0 = decoder?.codec }
            return decoder
        }

        if videoDecoderNumber == 2 {
            playback.withLock { $0?.stop() }
            if sourceReleased.wait(timeout: .now() + 1) == .success {
                // The format went with the extractor, so making a decoder from it would read freed memory.
                extractorWasReleased.store(true, ordering: .releasing)
                return nil
            }
        }

        return MediaPlayback.Decoder(format: format, window: window)
    }
}
#endif
