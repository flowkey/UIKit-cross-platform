#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    func demuxLoop(source: MediaSource) {
        guard let extractor = MediaExtractor(source: source) else {
            shared.withLock { $0.formatsAreKnown = true }
            playbackWake.signal()
            onMain { $0.onFailure?() }
            return
        }

        let videoTrack = extractor.tracks.first(where: { $0.isVideo })
        let audioTrack = extractor.tracks.first(where: { $0.isAudio })
        for track in [videoTrack, audioTrack].compactMap({ $0 }) {
            _ = AMediaExtractor_selectTrack(extractor.extractor, track.index)
        }

        let durationMicroseconds = extractor.tracks.lazy.map { $0.durationMicroseconds }.max() ?? 0
        let videoSize = videoTrack.flatMap { extractor.format(of: $0) }.flatMap { self.videoSize(of: $0) }
        let imageReader = videoSize.flatMap { makeImageReader(width: $0.width, height: $0.height) }
        if let videoSize {
            let size = CGSize(width: CGFloat(videoSize.width), height: CGFloat(videoSize.height))
            onMain { $0.onVideoSize?(size) }
        }

        let videoFormat = imageReader == nil ? nil : videoTrack.flatMap { extractor.format(of: $0) }
        if imageReader?.imagesAreReadOnCPU == true {
            // A decoder rendering to a surface otherwise outputs IMPLEMENTATION_DEFINED buffers, which a YUV reader
            // rejects, so no image arrives. Android's CTS ImageReaderDecoderTest asks for flexible YUV the same way.
            videoFormat?.withFormat {
                AMediaFormat_setInt32($0, MediaFormatKey.colorFormat, VideoImageReader.flexibleYUVColorFormat)
            }
        }

        shared.withLock {
            $0.videoFormat = videoFormat
            $0.audioFormat = audioTrack.flatMap { extractor.format(of: $0) }
            $0.hasAudio = $0.audioFormat != nil
            $0.durationMicroseconds = durationMicroseconds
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
            var packet = readPacket(from: extractor, trackIndex: trackIndex)
            if trackIndex == videoTrack?.index, videoTrack?.mime == "video/avc" {
                packet.isDisposable = isDisposableH264Sample(packet.bytes)
            }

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
    }

    private func videoSize(of videoFormat: MediaFormat) -> (width: Int, height: Int)? {
        guard
            let width = videoFormat.withFormat({ mediaFormatInteger($0, MediaFormatKey.width) }),
            let height = videoFormat.withFormat({ mediaFormatInteger($0, MediaFormatKey.height) })
        else {
            return nil
        }

        return (width, height)
    }

    /// A reader for the decoder's images, which reports each one as a frame.
    private func makeImageReader(width: Int, height: Int) -> VideoImageReader? {
        VideoImageReader(width: width, height: height, onImage: { [weak self] in
            self?.onMain { $0.onFrame?() }
        })
    }

    /// The sample at the extractor's position, which it then advances past. A negative `trackIndex` is the end.
    private func readPacket(from extractor: MediaExtractor, trackIndex: Int) -> Packet {
        var packet = Packet(bytes: [], microseconds: 0, isEnd: trackIndex < 0, isSync: false)
        if trackIndex < 0 {
            return packet
        }

        let size = max(Int(AMediaExtractor_getSampleSize(extractor.extractor)), 0)
        packet.bytes = [UInt8](unsafeUninitializedCapacity: size, initializingWith: { buffer, count in
            count = min(max(0, AMediaExtractor_readSampleData(extractor.extractor, buffer.baseAddress, size)), size)
        })

        packet.microseconds = AMediaExtractor_getSampleTime(extractor.extractor)
        let flags = AMediaExtractor_getSampleFlags(extractor.extractor)
        packet.isSync = flags & UInt32(AMEDIAEXTRACTOR_SAMPLE_FLAG_SYNC) != 0
        _ = AMediaExtractor_advance(extractor.extractor)
        return packet
    }
}
#endif
