#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    func decodeLoop() {
        var setup = (isStopped: false, isKnown: false)
        while !setup.isKnown, !setup.isStopped {
            _ = playbackWake.wait(timeout: .now() + .milliseconds(100))
            setup = shared.withLock { ($0.isStopped, $0.formatsAreKnown) }
        }

        let (videoFormat, audioFormat, imageReader) = shared.withLock {
            ($0.videoFormat, $0.audioFormat, $0.imageReader)
        }

        var video = videoFormat.flatMap { Decoder(format: $0, window: imageReader?.window) }
        var audio = audioFormat.flatMap { Decoder(format: $0, window: nil) }
        if (videoFormat != nil && video == nil) || (audioFormat != nil && audio == nil) {
            onMain { $0.onFailure?() }
        }

        var audioState = AudioState()
        // The first frame is shown as a seek to the start shows it, so a paused player has a picture.
        var videoSeekTarget: (microseconds: Int64, tolerance: Int64)? = video == nil ? nil : (0, 0)
        var isWaiting = false
        var reportedEnd = false

        /// Demuxed packets taken from `shared`, waiting for room in their codec.
        var videoPackets: [Packet] = []
        var audioPackets: [Packet] = []

        defer {
            video = nil
            audio = nil
            audioOutput.withLock { $0 = nil }
            withExtendedLifetime(imageReader) {}
        }

        while true {
            let commands = shared.withLock { state in
                // A seek waits until the one in flight shows its frame, then the newest is taken.
                // Restarting the decoder for every scrub step would never finish one.
                let seek = videoSeekTarget == nil ? state.pendingSeek : nil
                defer {
                    if seek != nil {
                        state.pendingSeek = nil
                    }

                    state.speedChanged = false
                }

                return (isStopped: state.isStopped, seek: seek, speed: state.speedChanged ? state.speed : nil)
            }

            if commands.isStopped {
                return
            }

            if let speed = commands.speed {
                audioState.stretch?.speed = speed
                audioOutput.withLock { $0?.changeSpeed(to: speed) }
            }

            if let seek = commands.seek {
                let target = seek.target
                let videoCanDecodeForward = video.map {
                    !$0.outputEnded && target >= $0.decodedUpTo && target - $0.decodedUpTo < 1_000_000
                } ?? false

                let audioCanDecodeForward = audio.map { !$0.outputEnded && target >= $0.decodedUpTo } ?? true
                if !(videoCanDecodeForward && audioCanDecodeForward) {
                    shared.withLock { state in
                        state.generation += 1
                        state.demuxerSeek = target
                        state.videoPackets.removeAll()
                        state.audioPackets.removeAll()
                        state.queuedBytes = 0
                    }

                    videoPackets.removeAll()
                    audioPackets.removeAll()
                    demuxWake.signal()

                    if video != nil {
                        // Qualcomm's decoders sometimes take no input again after a flush, so a seek that goes back
                        // starts a new decoder. The old one goes first, as the reader's window takes one producer at
                        // a time.
                        video = nil
                        video = videoFormat.flatMap { Decoder(format: $0, window: imageReader?.window) }
                        if video == nil {
                            onMain { $0.onFailure?() }
                        }
                    }

                    audio?.flush()
                }

                videoSeekTarget = video == nil ? nil : (target, seek.tolerance)
                audioState.trimBefore = target
                audioState.pending.removeAll()
                audioState.stretch?.reset()
                audioState.segmentStart = target

                let speed = shared.withLock { $0.speed }
                audioOutput.withLock { $0?.discard(startingAt: target, speed: speed) }
                reportedEnd = false
                if video == nil {
                    clock.withLock { $0.seekTarget = nil }
                }
            }

            // Packets are taken under the lock and fed outside it.
            // A codec call can block, around a flush for example, and the main thread takes the same lock every frame.
            var progressed = false
            shared.withLock { state in
                videoPackets.append(contentsOf: state.videoPackets)
                audioPackets.append(contentsOf: state.audioPackets)
                state.videoPackets.removeAll(keepingCapacity: true)
                state.audioPackets.removeAll(keepingCapacity: true)
            }

            var fedBytes = 0
            while let bytes = video?.feed(from: &videoPackets) {
                fedBytes += bytes
            }

            while let bytes = audio?.feed(from: &audioPackets) {
                fedBytes += bytes
            }

            if fedBytes > 0 {
                shared.withLock { $0.queuedBytes -= fedBytes }
                progressed = true
                demuxWake.signal()
            }

            var waitMicroseconds: Int64 = isRunning ? 10_000 : 50_000
            if let video, advanceVideo(video, seekTarget: &videoSeekTarget, waitMicroseconds: &waitMicroseconds) {
                progressed = true
            }

            if let audio, advanceAudio(audio, state: &audioState) {
                progressed = true
            }

            if isRunning {
                let output = audioOutput.withLock { $0 }
                let videoEnded = video?.outputEnded ?? true
                let audioEnded = audio.map {
                    $0.outputEnded && audioState.pending.isEmpty && (output?.bufferedFrames ?? 0) == 0
                } ?? true

                if videoEnded, audioEnded, !reportedEnd {
                    reportedEnd = true
                    onMain { $0.onEnd?() }
                }

                let starved = if audio != nil {
                    !audioEnded && (output?.bufferedFrames ?? 0) == 0
                } else {
                    !videoEnded && video?.pendingOutput == nil && shared.withLock { $0.videoPackets.isEmpty }
                }

                if starved != isWaiting {
                    isWaiting = starved
                    onMain { $0.onWaitingChange?(starved) }
                }
            } else if isWaiting {
                isWaiting = false
                onMain { $0.onWaitingChange?(false) }
            }

            if !progressed {
                let timeout = Int(max(waitMicroseconds, 1_000))
                _ = playbackWake.wait(timeout: .now() + .microseconds(timeout))
            }
        }
    }
}
#endif
