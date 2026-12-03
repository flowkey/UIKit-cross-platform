#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    func demuxLoop() {
        guard let extractor = MediaExtractor(reader: reader) else {
            shared.withLock { $0.formatsAreKnown = true }
            playbackWake.signal()
            onMain { $0.onFailure?() }
            return
        }

        let videoTrack = extractor.tracks.first { $0.isVideo }
        let audioTrack = extractor.tracks.first { $0.isAudio }
        for track in [videoTrack, audioTrack].compactMap({ $0 }) {
            _ = AMediaExtractor_selectTrack(extractor.extractor, track.index)
        }

        let imageReader = videoTrack.flatMap { makeImageReader(for: $0) }
        shared.withLock {
            $0.videoFormat = imageReader == nil ? nil : videoTrack?.format
            $0.audioFormat = audioTrack?.format
            $0.imageReader = imageReader
            $0.formatsAreKnown = true
        }

        playbackWake.signal()

        var generation = 0
        var reachedEnd = false
        while true {
            let (isStopped, seek, currentGeneration, isFull) = shared.withLock { state in
                defer { state.demuxerSeek = nil }
                let isFull = state.queuedBytes >= Self.maximumQueuedBytes
                return (state.isStopped, state.demuxerSeek, state.generation, isFull)
            }

            if isStopped {
                break
            }

            if let seek {
                _ = AMediaExtractor_seekTo(extractor.extractor, seek, AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC)
                generation = currentGeneration
                reachedEnd = false
            }

            if reachedEnd || isFull {
                _ = demuxWake.wait(timeout: .now() + .milliseconds(100))
                continue
            }

            let trackIndex = Int(AMediaExtractor_getSampleTrackIndex(extractor.extractor))
            let packet = readPacket(from: extractor, trackIndex: trackIndex)
            reachedEnd = packet.isEnd

            shared.withLock { state in
                guard state.generation == generation, state.demuxerSeek == nil else {
                    return
                }

                if packet.isEnd {
                    state.videoPackets.append(packet)
                    state.audioPackets.append(packet)
                } else if trackIndex == videoTrack?.index {
                    state.videoPackets.append(packet)
                } else if trackIndex == audioTrack?.index {
                    state.audioPackets.append(packet)
                }

                state.queuedBytes += packet.bytes.count
            }

            playbackWake.signal()
        }

        // The formats belong to the extractor's tracks.
        // The decoding thread is done with them once it is told to stop.
        withExtendedLifetime(extractor) {}
    }

    private func makeImageReader(for videoTrack: MediaExtractor.Track) -> VideoImageReader? {
        guard
            let width = mediaFormatInteger(videoTrack.format, AMEDIAFORMAT_KEY_WIDTH),
            let height = mediaFormatInteger(videoTrack.format, AMEDIAFORMAT_KEY_HEIGHT)
        else {
            return nil
        }

        return VideoImageReader(width: width, height: height)
    }

    /// The sample at the extractor's position, which it then advances past. A negative `trackIndex` is the end.
    private func readPacket(from extractor: MediaExtractor, trackIndex: Int) -> Packet {
        var packet = Packet(bytes: [], microseconds: 0, isEnd: trackIndex < 0)
        if trackIndex < 0 {
            return packet
        }

        let size = max(Int(AMediaExtractor_getSampleSize(extractor.extractor)), 0)
        packet.bytes = [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            count = min(max(0, AMediaExtractor_readSampleData(extractor.extractor, buffer.baseAddress, size)), size)
        }

        packet.microseconds = AMediaExtractor_getSampleTime(extractor.extractor)
        _ = AMediaExtractor_advance(extractor.extractor)
        return packet
    }
}
#endif
