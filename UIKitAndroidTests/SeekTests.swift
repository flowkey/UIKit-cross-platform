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
        defer { player.playback.stop() }
        #expect(await player.waitForFrame(at: 0))

        for target: Int64 in [2_500_000, 200_000, 1_500_000] {
            player.playback.seek(to: target, tolerance: 0)
            #expect(await player.waitForFrame(at: target))
        }

        #expect(player.probe.videoDecoderCount.load(ordering: .relaxed) == 1)
    }

    /// A decoder that takes no input after a flush, as a Nokia X20's sometimes did, is replaced by a new one.
    @Test func aDecoderThatTakesNoInputAfterAFlushIsReplaced() async throws {
        let player = try SeekingPlayer()
        defer { player.playback.stop() }
        #expect(await player.waitForFrame(at: 0))

        // A stopped codec has no input buffers, as the X20's had none after its flush.
        player.probe.stopFirstVideoCodec()
        player.playback.seek(to: 2_500_000, tolerance: 0)
        #expect(await player.waitForFrame(at: 2_500_000))
        #expect(player.probe.videoDecoderCount.load(ordering: .relaxed) == 2)
    }

    /// A seek that comes while an earlier one decodes toward its target goes on at once, so the earlier one never shows.
    @Test func aNewSeekAbandonsTheOneInFlight() async throws {
        let player = try SeekingPlayer()
        defer { player.playback.stop() }
        #expect(await player.waitForFrame(at: 0))

        // The demuxer can't read the first seek's samples, so it is still in flight when the second comes.
        player.probe.readsAreHeld.store(true, ordering: .releasing)
        for target: Int64 in [2_500_000, 200_000] {
            player.playback.seek(to: target, tolerance: 0)
            _ = await wait(seconds: 1, until: { player.playback.shared.withLock { $0.pendingSeek == nil } })
        }

        player.probe.readsAreHeld.store(false, ordering: .releasing)
        #expect(await player.waitForFrame(at: 200_000))
        #expect(player.shownFrames.allSatisfy { $0 <= 200_000 })
    }

    /// A seek forward shows the frames between the one on screen and its target, and a seek back none before its target.
    @Test func aSeekShowsOnlyFramesTowardItsTarget() async throws {
        let player = try SeekingPlayer()
        defer { player.playback.stop() }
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
    }
}

/// A paused player of `video.mp4`, which records the time of each frame it shows.
@MainActor
final class SeekingPlayer {
    let playback: MediaPlayback
    let probe = DecoderProbe()
    private(set) var shownFrames: [Int64] = []

    init() throws {
        let probe = self.probe
        let file = try testMediaSource(named: "video.mp4", onRelease: {})
        let source = MediaSource(size: file.size, read: { position, destination, byteCount in
            while probe.readsAreHeld.load(ordering: .acquiring) {
                usleep(1_000)
            }

            return file.read(position, destination, byteCount)
        })

        playback = MediaPlayback(source: source, makeDecoder: { probe.makeDecoder(format: $0, window: $1) })
        playback.onFrame = { [weak self] in self?.takeImages() }
    }

    /// Waits until the frame at `microseconds` is shown. Returns whether it was.
    func waitForFrame(at microseconds: Int64) async -> Bool {
        let frameDuration: Int64 = 33_333
        let frames = microseconds ..< microseconds + frameDuration
        return await wait(seconds: 10, until: { shownFrames.contains(where: { frames.contains($0) }) })
    }

    /// Takes every image in the reader, in the order the decoder rendered them.
    private func takeImages() {
        guard let reader = playback.imageReader else {
            return
        }

        var image: OpaquePointer?
        while AImageReader_acquireNextImage(reader.reader, &image) == AMEDIA_OK, let acquiredImage = image {
            var nanoseconds: Int64 = 0
            _ = AImage_getTimestamp(acquiredImage, &nanoseconds)
            shownFrames.append(nanoseconds / 1000)
            AImage_delete(acquiredImage)
            image = nil
        }
    }
}

final class DecoderProbe: Sendable {
    let videoDecoderCount = Atomic(0)
    /// Holds the demuxer in its next read until it is false again.
    let readsAreHeld = Atomic(false)
    /// The first video decoder's codec, until it is deleted.
    private let firstVideoCodec = Mutex<OpaquePointer?>(nil)

    func makeDecoder(format: OpaquePointer, window: OpaquePointer?) -> MediaPlayback.Decoder? {
        let decoder = MediaPlayback.Decoder(format: format, window: window)
        if window != nil, videoDecoderCount.add(1, ordering: .relaxed).newValue == 1 {
            firstVideoCodec.withLock { $0 = decoder?.codec }
        }

        return decoder
    }

    func stopFirstVideoCodec() {
        firstVideoCodec.withLock { codec in
            if let codec {
                _ = AMediaCodec_stop(codec)
            }

            codec = nil
        }
    }
}
#endif
