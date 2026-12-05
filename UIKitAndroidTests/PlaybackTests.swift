#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization
import Testing
@testable import UIKit

@MainActor
struct PlaybackTests {
    /// Readiness doesn't wait for a video frame, which a file without video never shows.
    @Test(arguments: ["audio-only.m4a", "video.mp4"])
    func anItemBecomesReadyToPlay(file: String) async throws {
        let playback = MediaPlayback(source: try testMediaSource(named: file, onRelease: {}))
        let player = AVPlayer(playerItem: nil, playback: playback)

        #expect(await wait(seconds: 10, until: { player.status == .readyToPlay }))
    }

    /// A player that played to the end reports the file's duration, as AVFoundation does.
    ///
    /// Apps compare that time with the duration to see that the end was reached. The last audio heard ends earlier.
    @Test(arguments: ["audio-only.m4a", "video.mp4"])
    func theTimeAtTheEndIsTheDuration(file: String) async throws {
        let extractor = try #require(MediaExtractor(source: try testMediaSource(named: file, onRelease: {})))
        let durationMicroseconds = try #require(extractor.tracks.lazy.map { $0.durationMicroseconds }.max())

        let playback = MediaPlayback(source: try testMediaSource(named: file, onRelease: {}))
        let player = AVPlayer(playerItem: nil, playback: playback)
        player.actionAtItemEnd = .pause
        #expect(await wait(seconds: 10, until: { player.status == .readyToPlay }))

        player.play()
        #expect(await wait(seconds: 10, until: { player.rate == 0 }))
        #expect(player.currentTime() == CMTime(microseconds: durationMicroseconds))
    }

    /// A seek back from the end plays on from the seek's target.
    @Test func aSeekFromTheEndPlaysOnFromItsTarget() async throws {
        let playback = MediaPlayback(source: try testMediaSource(named: "video.mp4", onRelease: {}))
        let player = AVPlayer(playerItem: nil, playback: playback)
        player.actionAtItemEnd = .pause
        #expect(await wait(seconds: 10, until: { player.status == .readyToPlay }))

        player.play()
        #expect(await wait(seconds: 10, until: { player.rate == 0 }))

        player.seek(to: CMTime(seconds: 1, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        #expect(await wait(seconds: 10, until: { player.currentTime().microseconds > 1_000_000 }))
        #expect(player.currentTime().microseconds < 2_000_000)
    }

    /// A paused seek shows its frame, so the image is in the reader when the layer is told to draw it.
    @Test func eachShownFrameIsInTheReader() async throws {
        let playback = MediaPlayback(source: try testMediaSource(named: "video.mp4", onRelease: {}))
        let player = AVPlayer(playerItem: nil, playback: playback)
        let frames = ShownFrames()
        player.frameObserver = { frames.takeImage(from: playback) }
        #expect(await wait(seconds: 10, until: { frames.count == 1 }))

        for target in [1.5, 0.2, 2.5, 0.9, 2.0, 0.4, 1.2, 2.8, 0.1, 1.7] {
            let shownCount = frames.count
            let time = CMTime(seconds: target, preferredTimescale: 1000)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            #expect(await wait(seconds: 10, until: { frames.count > shownCount }))
        }

        #expect(frames.missingImageCount == 0)
    }
}

@MainActor
private final class ShownFrames {
    private(set) var count = 0
    private(set) var missingImageCount = 0

    func takeImage(from playback: MediaPlayback) {
        count += 1

        var image: OpaquePointer?
        guard
            let reader = playback.imageReader,
            AImageReader_acquireNextImage(reader.reader, &image) == AMEDIA_OK
        else {
            missingImageCount += 1
            return
        }

        if let image {
            AImage_delete(image)
        }
    }
}
#endif
