#if os(Android)
import Testing
@testable import UIKit

@MainActor
struct SeekAudioTests {
    /// Audio waits for a video seek's frame for at most a second, so a video that shows nothing doesn't silence it.
    @Test func audioGoesOnWhenAVideoSeekShowsNothing() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        // The seek decodes on, so no flush replaces the stopped codec, and the seek never shows its frame.
        player.probe.stopFirstVideoCodec()
        player.playback.seek(to: 200_000, tolerance: 0)
        #expect(await wait(seconds: 5, until: { player.playback.audioOutput.withLock { $0?.bufferedFrames ?? 0 } > 0 }))
        await player.stop()
    }

    /// Audio held for a video seek is not reported as waiting for data.
    @Test func audioHeldForASeekIsNotWaiting() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        var waitingReports: [Bool] = []
        player.playback.onWaitingChange = { waitingReports.append($0) }
        player.playback.play()
        #expect(await wait(seconds: 5, until: { player.playback.audioOutput.withLock { $0?.bufferedFrames ?? 0 } > 0 }))

        // The seek never shows its frame, so audio is held for a second.
        let reportCount = waitingReports.count
        player.probe.stopFirstVideoCodec()
        player.playback.seek(to: 200_000, tolerance: 0)
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(!waitingReports.dropFirst(reportCount).contains(true))
        await player.stop()
    }
}
#endif
