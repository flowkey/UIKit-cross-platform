#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization
import Testing
@testable import UIKit

@MainActor
struct SeekTests {
    /// A seek the decoder can't reach by decoding forward flushes it, as making a new one takes about 100 ms.
    @Test func aSeekBackKeepsTheVideoDecoder() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        for target: Int64 in [2_500_000, 200_000, 1_500_000] {
            player.playback.seek(to: target, tolerance: 0)
            #expect(await player.waitForFrame(at: target))
        }

        #expect(player.probe.videoDecoderCount.load(ordering: .relaxed) == 1)
        await player.stop()
    }

    /// A decoder that takes no input after a flush, as a Nokia X20's sometimes did, is replaced by a new one.
    @Test func aDecoderThatTakesNoInputAfterAFlushIsReplaced() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        player.probe.stopFirstVideoCodec()
        player.playback.seek(to: 2_500_000, tolerance: 0)
        #expect(await player.waitForFrame(at: 2_500_000))
        #expect(player.probe.videoDecoderCount.load(ordering: .relaxed) == 2)
        await player.stop()
    }

    /// A seek stuck for a second without a frame gives way to a newer one, and its own frame never shows.
    @Test func aStuckSeekGivesWayToANewerOne() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        // The demuxer can't read the first seek's samples, so it is still in flight when the second comes.
        player.probe.readsAreHeld.store(true, ordering: .releasing)
        for target: Int64 in [2_500_000, 200_000] {
            player.playback.seek(to: target, tolerance: 0)
            _ = await wait(seconds: 2, until: { player.playback.shared.withLock { $0.pendingSeek == nil } })
        }

        player.probe.readsAreHeld.store(false, ordering: .releasing)
        #expect(await player.waitForFrame(at: 200_000))
        #expect(player.shownFrames.allSatisfy { $0 <= 200_000 })
        await player.stop()
    }

    /// A seek forward shows the frames between the one on screen and its target. A seek back shows only its target.
    @Test func aSeekShowsOnlyFramesTowardItsTarget() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        player.playback.seek(to: 2_800_000, tolerance: 0)
        #expect(await player.waitForFrame(at: 2_800_000))
        let framesForward = player.shownFrames.dropFirst()
        #expect(framesForward.count > 1)
        #expect(zip(framesForward, framesForward.dropFirst()).allSatisfy { $0 < $1 })
        #expect(framesForward.last == 2_800_000)

        let forwardCount = player.shownFrames.count
        player.playback.seek(to: 1_500_000, tolerance: 0)
        #expect(await player.waitForFrame(at: 1_500_000))
        #expect(Array(player.shownFrames.dropFirst(forwardCount)) == [1_500_000])
        await player.stop()
    }

    /// A scrub forward that outruns the decoder restarts at a sync sample instead of decoding every frame up to it.
    @Test func aScrubAheadOfTheDecoderRestartsAtASyncSample() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        // Decoding to a target takes tens of reads, which each take 300 µs here.
        player.probe.readDelayMicroseconds.store(300, ordering: .relaxed)
        let generation = player.playback.shared.withLock { $0.generation }
        for target in stride(from: Int64(100_000), through: 2_900_000, by: 100_000) {
            player.playback.seek(to: target, tolerance: 0)
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(await player.waitForFrame(at: 2_900_000))
        #expect(player.playback.shared.withLock { $0.generation } > generation)
        await player.stop()
    }

    /// A seek back to a frame the decoder has yet to reach decodes on, as a scrub back inside one GOP does.
    @Test func aSeekBackAheadOfTheDecoderDecodesOn() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        // Each read takes 10 ms, so the decoder is still on its way when the second seek comes.
        player.probe.readDelayMicroseconds.store(10_000, ordering: .relaxed)
        player.playback.seek(to: 2_900_000, tolerance: 0)
        #expect(await wait(seconds: 10, until: { player.shownFrames.contains(where: { $0 >= 2_000_000 }) }))

        let generation = player.playback.shared.withLock { $0.generation }
        player.playback.seek(to: 2_400_000, tolerance: 0)
        #expect(await player.waitForFrame(at: 2_400_000))
        #expect(player.playback.shared.withLock { $0.generation } == generation)
        await player.stop()
    }

    /// A decoder flushed before its first output could lose its codec-specific data, so a seek then makes a new one.
    @Test func aSeekBeforeTheFirstFrameMakesANewDecoder() async throws {
        let player = try SeekingPlayer(readsAreHeld: true)
        player.playback.seek(to: 2_500_000, tolerance: 0)
        player.probe.readsAreHeld.store(false, ordering: .releasing)

        #expect(await player.waitForFrame(at: 2_500_000))
        #expect(player.probe.videoDecoderCount.load(ordering: .relaxed) == 2)
        await player.stop()
    }

    /// Seeks that each restart decoding, coming faster than one decodes to its target, still show frames.
    @Test func aStreamOfSeeksKeepsShowingFrames() async throws {
        let player = try SeekingPlayer()
        #expect(await player.waitForFrame(at: 0))

        // Decoding to a target takes tens of reads, which each take 300 µs here.
        player.probe.readDelayMicroseconds.store(300, ordering: .relaxed)
        let shownCount = player.shownFrames.count
        for target: Int64 in Array(repeating: [2_900_000, 1_900_000, 900_000], count: 120).joined() {
            player.playback.seek(to: target, tolerance: 0)
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(player.shownFrames.count - shownCount >= 3)
        await player.stop()
    }
}
#endif
