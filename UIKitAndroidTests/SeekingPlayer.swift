#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization
import Testing
@testable import UIKit

/// A paused player of `video.mp4`, which records the time of each frame it shows.
@MainActor
final class SeekingPlayer {
    let playback: MediaPlayback
    let probe: DecoderProbe
    private(set) var shownFrames: [Int64] = []

    /// With `readsAreHeld`, the player reads nothing of the file until `probe.readsAreHeld` is false.
    init(readsAreHeld: Bool = false) throws {
        let probe = DecoderProbe()
        probe.readsAreHeld.store(readsAreHeld, ordering: .releasing)
        self.probe = probe
        let onRelease: @Sendable () -> Void = { probe.sourceIsReleased.store(true, ordering: .releasing) }
        let file = try testMediaSource(named: "video.mp4", onRelease: onRelease)
        let source = MediaSource(size: file.size, read: { position, destination, byteCount in
            while probe.readsAreHeld.load(ordering: .acquiring) {
                usleep(1_000)
            }

            usleep(UInt32(probe.readDelayMicroseconds.load(ordering: .relaxed)))

            return file.read(position, destination, byteCount)
        })

        playback = MediaPlayback(source: source, makeDecoder: { probe.makeDecoder(format: $0, window: $1) })
        playback.onFrame = { [weak self] in self?.takeImages() }
    }

    /// Stops the player and waits until it has let go of its decoders and the file.
    ///
    /// A test process that exits while a codec is being deleted crashes in the codec's own threads.
    func stop() async {
        playback.stop()
        _ = await wait(seconds: 10, until: { probe.sourceIsReleased.load(ordering: .acquiring) })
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
    let readDelayMicroseconds = Atomic(0)
    let sourceIsReleased = Atomic(false)
    private let firstVideoCodec = Mutex<OpaquePointer?>(nil)

    func makeDecoder(format: OpaquePointer, window: OpaquePointer?) -> MediaPlayback.Decoder? {
        let decoder = MediaPlayback.Decoder(format: format, window: window)
        if window != nil, videoDecoderCount.add(1, ordering: .relaxed).newValue == 1 {
            firstVideoCodec.withLock { $0 = decoder?.codec }
        }

        return decoder
    }

    /// Stops the first video codec, which then takes no input and gives no output, as the X20's took none after a
    /// flush. MediaCodec takes calls from any thread.
    func stopFirstVideoCodec() {
        firstVideoCodec.withLock { codec in
            if let codec {
                _ = AMediaCodec_stop(codec)
            }
        }
    }
}
#endif
