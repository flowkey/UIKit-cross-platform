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

    /// Drops every queued packet, has the demuxer go on from the sync sample before `target`, and resets the decoders.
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

        if decoding.video != nil {
            // Qualcomm's decoders sometimes take no input again after a flush, so a seek the decoder can't reach by
            // decoding forward starts a new decoder. The old one goes first, as the reader's window takes one
            // producer at a time.
            decoding.video = nil
            decoding.video = decoding.videoFormat.flatMap { makeDecoder($0, decoding.imageReader?.window) }
            if decoding.video == nil {
                onMain { $0.onFailure?() }
            }
        }

        decoding.audio?.flush()
    }
}
#endif
