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
            AImageReader_acquireLatestImage(reader.reader, &image) == AMEDIA_OK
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
