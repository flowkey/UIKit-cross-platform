#if os(Android)
import Testing
@testable import UIKit

@MainActor
struct SeekAudioTests {
    /// Audio waits for a video seek's frame for at most a second, so a video that shows nothing doesn't silence it.
    @Test func audioGoesOnWhenAVideoSeekShowsNothing() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        // The seek never shows its frame.
        player.probe.videoDecodersAreStalled.store(true, ordering: .relaxed)
        player.playback.seek(to: 900_000, tolerance: 0)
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
        // Audio that has only just started can run dry for a moment, which is waiting.
        #expect(await wait(seconds: 5, until: { player.playback.currentMicroseconds() > 300_000 }))

        // The seek never shows its frame, so audio is held for a second.
        let reportCount = waitingReports.count
        player.probe.videoDecodersAreStalled.store(true, ordering: .relaxed)
        print("DBGSTARVE seek at \(MediaPlayback.nanoseconds() / 1_000_000)")
        player.playback.seek(to: 900_000, tolerance: 0)
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(!waitingReports.dropFirst(reportCount).contains(true))
        await player.stop()
    }
}
#endif
