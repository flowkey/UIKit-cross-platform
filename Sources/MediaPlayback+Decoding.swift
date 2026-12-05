#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    func decodeLoop() {
        var setup = (isStopped: false, isKnown: false)
        while !setup.isKnown {
            _ = playbackWake.wait(timeout: .now() + .milliseconds(100))
            setup = shared.withLock { ($0.isStopped, $0.formatsAreKnown) }
            if setup.isStopped {
                return
            }
        }

        let (videoFormat, audioFormat, imageReader, extractor) = shared.withLock { state in
            defer { state.extractor = nil }
            return (state.videoFormat, state.audioFormat, state.imageReader, state.extractor)
        }

        var decoding = DecodingState(
            durationMicroseconds: extractor?.tracks.lazy.map { $0.durationMicroseconds }.max() ?? 0,
            videoFormat: videoFormat,
            imageReader: imageReader,
            video: videoFormat.flatMap { makeDecoder($0, imageReader?.window) },
            audio: audioFormat.flatMap { makeDecoder($0, nil) }
        )

        let videoIsReady = videoFormat == nil || decoding.video != nil
        let audioIsReady = audioFormat == nil || decoding.audio != nil
        if videoIsReady && audioIsReady && (decoding.video != nil || decoding.audio != nil) {
            onMain { $0.onReady?() }
        } else {
            onMain { $0.onFailure?() }
        }

        // The first frame is shown as a seek to the start shows it, so a paused player has a picture.
        decoding.videoSeekTarget = decoding.video == nil ? nil : (0, 0)
        defer {
            decoding.video = nil
            decoding.audio = nil
            audioOutput.withLock { $0 = nil }
            withExtendedLifetime(extractor) {}
        }

        while decodeTurn(&decoding) {}
    }

    /// One turn of the decoding loop, which waits when nothing happened. Returns whether to go on.
    private func decodeTurn(_ decoding: inout DecodingState) -> Bool {
        let commands = shared.withLock { state in
            // Packets are taken under the lock and fed outside it. A seek decides by the sync samples among them.
            // A codec call can block, around a flush for example, and the main thread takes the same lock every frame.
            decoding.take(videoPackets: state.videoPackets)
            decoding.audioPackets.append(contentsOf: state.audioPackets)
            state.videoPackets.removeAll(keepingCapacity: true)
            state.audioPackets.removeAll(keepingCapacity: true)

            let seek = state.pendingSeek.flatMap { seekStartsNow(to: $0.target, decoding: decoding) ? $0 : nil }
            defer {
                if seek != nil {
                    state.pendingSeek = nil
                }

                state.speedChanged = false
            }

            return (isStopped: state.isStopped, seek: seek, speed: state.speedChanged ? state.speed : nil)
        }

        if commands.isStopped {
            return false
        }

        if let speed = commands.speed {
            decoding.audioState.stretch?.speed = speed
            audioOutput.withLock { $0?.changeSpeed(to: speed) }
        }

        if let seek = commands.seek {
            applySeek(to: seek.target, tolerance: seek.tolerance, decoding: &decoding)
        }

        var waitMicroseconds: Int64 = isRunning ? 10_000 : 50_000
        let progressed: Bool
        do {
            progressed = try advance(&decoding, waitMicroseconds: &waitMicroseconds)
        } catch {
            onMain { $0.onFailure?() }
            return false
        }

        reportEndAndWaiting(&decoding)
        if !progressed {
            let timeout = Int(clamping: max(waitMicroseconds, 1_000))
            _ = playbackWake.wait(timeout: .now() + .microseconds(timeout))
        }

        return true
    }

    /// Feeds the demuxed packets to the decoders and moves their output on. Returns whether anything happened.
    ///
    /// `waitMicroseconds` shrinks to the time until a kept video frame is due.
    private func advance(_ decoding: inout DecodingState, waitMicroseconds: inout Int64) throws(Failure) -> Bool {
        var fedBytes = decoding.skipDisposableVideoPackets()
        while let bytes = try decoding.video?.feed(from: &decoding.videoPackets) {
            fedBytes += bytes + decoding.skipDisposableVideoPackets()
        }

        if decoding.video?.takesNoInputAfterFlush == true {
            // A Nokia X20's `c2.qti.avc.decoder` (Snapdragon 480) sometimes took no input again after a flush.
            remakeVideoDecoder(&decoding, because: "it took no input after a flush")
        }

        while !decoding.audioIsHeld, let bytes = try decoding.audio?.feed(from: &decoding.audioPackets) {
            fedBytes += bytes
        }

        var progressed = false
        if fedBytes > 0 {
            shared.withLock { $0.queuedBytes -= fedBytes }
            progressed = true
            demuxWake.signal()
        }

        if
            let video = decoding.video,
            advanceVideo(
                video,
                seekTarget: &decoding.videoSeekTarget,
                shownFrame: &decoding.shownVideoFrame,
                waitMicroseconds: &waitMicroseconds
            )
        {
            progressed = true
        }

        if let audio = decoding.audio, try advanceAudio(audio, state: &decoding.audioState) {
            progressed = true
        }

        return progressed
    }

    /// Reports the end once both decoders and the ring are done, and when playback starts or stops waiting for data.
    private func reportEndAndWaiting(_ decoding: inout DecodingState) {
        guard isRunning else {
            if decoding.isWaiting {
                decoding.isWaiting = false
                onMain { $0.onWaitingChange?(false) }
            }

            return
        }

        let bufferedFrames = audioOutput.withLock { $0?.bufferedFrames ?? 0 }
        let videoEnded = decoding.video?.outputEnded ?? true
        let audioEnded = decoding.audio.map {
            $0.outputEnded && decoding.audioState.pending.isEmpty && bufferedFrames == 0
        } ?? true

        if videoEnded, audioEnded, !decoding.reportedEnd {
            decoding.reportedEnd = true
            // The last audio heard ends before the file does, by up to a frame or an audio packet.
            let endMicroseconds = max(decoding.durationMicroseconds, currentMicroseconds())
            clock.withLock { $0.endMicroseconds = endMicroseconds }
            onMain { $0.onEnd?() }
        }

        let starved = if decoding.audio != nil {
            !audioEnded && bufferedFrames == 0 && !decoding.audioIsHeld
        } else {
            !videoEnded && decoding.video?.pendingOutput == nil && shared.withLock { $0.videoPackets.isEmpty }
        }

        if starved != decoding.isWaiting {
            decoding.isWaiting = starved
            onMain { $0.onWaitingChange?(starved) }
        }
    }
}
#endif
