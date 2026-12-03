#if os(Android)
import Synchronization

extension MediaPlayback {
    /// Starts showing the frame at `target`, or up to `tolerance` before it, and playing audio from `target`.
    ///
    /// A target the decoders can reach by decoding forward keeps them. Any other restarts demuxing at `target`.
    func applySeek(to target: Int64, tolerance: Int64, decoding: inout DecodingState) {
        let videoCanDecodeForward = decoding.video.map {
            let distance = target.saturatingSubtracting($0.decodedUpTo)
            return !$0.outputEnded && distance >= 0 && distance < 1_000_000
        } ?? false

        let audioCanDecodeForward = decoding.audio.map { !$0.outputEnded && target >= $0.decodedUpTo } ?? true
        if !(videoCanDecodeForward && audioCanDecodeForward) {
            restartDemuxing(at: target, decoding: &decoding)
        }

        decoding.videoSeekTarget = decoding.video == nil ? nil : (target, tolerance)
        decoding.audioState.trimBefore = target
        decoding.audioState.pending.removeAll()
        decoding.audioState.stretch?.reset()
        decoding.audioState.segmentStart = target

        let speed = shared.withLock { $0.speed }
        audioOutput.withLock { $0?.discard(startingAt: target, speed: speed) }
        decoding.reportedEnd = false
        if decoding.video == nil {
            clock.withLock { $0.seekTarget = nil }
        }
    }

    /// Drops every queued packet, has the demuxer go on from the sync sample before `target`, and flushes the decoders.
    private func restartDemuxing(at target: Int64, decoding: inout DecodingState) {
        shared.withLock { state in
            state.generation &+= 1
            state.demuxerSeek = target
            state.videoPackets.removeAll()
            state.audioPackets.removeAll()
            state.queuedBytes = 0
        }

        decoding.videoPackets.removeAll()
        decoding.audioPackets.removeAll()
        demuxWake.signal()

        // Until their first output, the decoders are taken to be at `target`, which they pass on the way.
        for decoder in [decoding.video, decoding.audio].compactMap({ $0 }) {
            decoder.flush()
            decoder.decodedUpTo = target
        }
    }

    /// Replaces the video decoder with a new one, which takes the packets the old one didn't.
    ///
    /// A Nokia X20's `c2.qti.avc.decoder` (Snapdragon 480) sometimes took no input again after a flush, so its seek
    /// never showed a frame. The old decoder goes first, as the reader's window takes one producer at a time.
    func remakeVideoDecoder(_ decoding: inout DecodingState) {
        print("The video decoder took no input after a flush, so a new one is made")
        let decodedUpTo = decoding.video?.decodedUpTo ?? 0
        decoding.video = nil
        decoding.video = decoding.videoFormat.flatMap { makeDecoder($0, decoding.imageReader?.window) }
        decoding.video?.decodedUpTo = decodedUpTo
        if decoding.video == nil {
            onMain { $0.onFailure?() }
        }
    }
}
#endif
