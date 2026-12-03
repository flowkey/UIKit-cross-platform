#if os(Android)
import Dispatch
import Synchronization
import Testing
@testable import UIKit

@MainActor
struct PlaybackStopTests {
    /// A seek the decoder can't reach by decoding forward makes a new video decoder from the track's format.
    ///
    /// The player stops while it does, and the demuxing thread ends. The format must outlive the decoder being made.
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
        #expect(!extractorWasReleased)
    }
}

private final class SeekProbe: Sendable {
    let playback = Mutex<MediaPlayback?>(nil)
    let sourceReleased = DispatchSemaphore(value: 0)
    let extractorWasReleased = Atomic(false)
    let seekDecoderIsMade = Atomic(false)
    private let videoDecoderCount = Atomic(0)

    /// Stops the player when the seek makes its video decoder, and waits a second for the demuxer to let go.
    func makeDecoder(format: OpaquePointer, window: OpaquePointer?) -> MediaPlayback.Decoder? {
        defer {
            if window != nil, videoDecoderCount.load(ordering: .relaxed) == 2 {
                seekDecoderIsMade.store(true, ordering: .releasing)
            }
        }

        let isVideo = window != nil
        if isVideo, videoDecoderCount.add(1, ordering: .relaxed).newValue == 2 {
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
