#if os(Android)
import Synchronization

extension MediaPlayback {
    /// Starts showing the frame at `target`, or up to `tolerance` before it, and playing audio from `target`.
    ///
    /// A target the decoders can reach by decoding forward keeps them. Any other restarts demuxing at `target`.
    func applySeek(to target: Int64, tolerance: Int64, decoding: inout DecodingState) {
        if restartsDemuxing(for: target, decoding: decoding) {
            restartDemuxing(at: target, decoding: &decoding)
        }

        decoding.videoSeekTarget = decoding.video == nil ? nil : (target, tolerance)
        decoding.videoSeekStart = (Self.nanoseconds(), decoding.shownVideoFrame)
        decoding.audioState.trimBefore = target
        decoding.audioState.pending.removeAll()
        decoding.audioState.stretch?.reset()
        decoding.audioState.segmentStart = target

        let speed = shared.withLock { $0.speed }
        audioOutput.withLock { $0?.discard(startingAt: target, speed: speed) }
        decoding.reportedEnd = false
        clock.withLock { $0.endMicroseconds = nil }
        if decoding.video == nil {
            endClockSeek(to: target)
        }
    }

    /// Whether a seek to `target` starts now, or waits for the seek in flight to show a frame.
    func seekStartsNow(to target: Int64, decoding: DecodingState) -> Bool {
        guard decoding.videoSeekTarget != nil, let start = decoding.videoSeekStart else {
            return true
        }

        if !restartsDemuxing(for: target, decoding: decoding) {
            return true
        }

        let hasShownFrame = decoding.shownVideoFrame != start.shownFrame
        let nanosecondsInFlight = Self.nanoseconds().saturatingSubtracting(start.nanoseconds)
        return !restartWaits(seekInFlightHasShownFrame: hasShownFrame, nanosecondsInFlight: nanosecondsInFlight)
    }

    /// Whether a seek to `target` can't be reached by the decoders decoding forward.
    private func restartsDemuxing(for target: Int64, decoding: DecodingState) -> Bool {
        let videoDecodesOn = decoding.video.map { video in
            let syncSample = decoding.videoPackets.last(where: {
                $0.isSync && $0.microseconds > video.decodedUpTo && $0.microseconds <= target
            })

            let lastPacket = decoding.videoPackets.last
            let isEndKnown = video.inputEnded || lastPacket?.isEnd == true
            let knownUpTo = isEndKnown ? Int64.max : max(lastPacket?.microseconds ?? .min, video.fedUpTo)
            let syncSampleOnTheWay = syncSampleOnTheWay(
                to: target,
                from: video.decodedUpTo,
                syncSampleRead: syncSample?.microseconds,
                knownUpTo: knownUpTo,
                lastSyncSample: decoding.lastSyncSample,
                syncSampleInterval: decoding.syncSampleInterval
            )

            return !video.outputEnded && decodesOn(to: target, from: video.decodedUpTo, syncSample: syncSampleOnTheWay)
        } ?? false

        // Audio that has taken nothing since a restart starts at its first queued packet, near where the video does.
        let audioDecodesOn = decoding.audio.map { audio in
            let restartPosition = decoding.audioPackets.first?.microseconds ?? decoding.video?.decodedUpTo ?? .max
            let position = audio.isAwaitingInputAfterFlush ? min(audio.decodedUpTo, restartPosition) : audio.decodedUpTo
            return !audio.outputEnded && target >= position
        } ?? true

        return !(videoDecodesOn && audioDecodesOn)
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
        decoding.lastSyncSample = nil
        decoding.audioPackets.removeAll()
        demuxWake.signal()

        // Android leaves a codec flushed before its first output without its codec-specific data, unless it keeps it.
        if decoding.video?.hasOutput == false {
            remakeVideoDecoder(&decoding, because: "it gave no output before a seek")
        }

        // Until they take a packet, the decoders are taken to be at `target`, which they pass on the way.
        for decoder in [decoding.video, decoding.audio].compactMap({ $0 }) {
            decoder.flush()
            decoder.decodedUpTo = target
        }
    }

    /// Replaces the video decoder with a new one, which takes the packets the old one didn't, from a sync sample.
    ///
    /// The old decoder goes first, as the reader's window takes one producer at a time.
    func remakeVideoDecoder(_ decoding: inout DecodingState, because reason: String) {
        print("A new video decoder is made, as \(reason)")
        let decodedUpTo = decoding.video?.decodedUpTo ?? 0
        decoding.video = nil
        decoding.video = decoding.videoFormat.flatMap { $0.withFormat { makeDecoder($0, decoding.imageReader?.window) } }
        decoding.video?.decodedUpTo = decodedUpTo
        // As a flushed one, it takes its output to start at its first packet.
        decoding.video?.flush()
        if decoding.video == nil {
            onMain { $0.onFailure?() }
        }
    }
}
#endif
