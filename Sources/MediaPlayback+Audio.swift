#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    /// Moves decoded audio on to the output.
    ///
    /// It makes or reopens the output when needed, writes what the ring takes of the pending samples, and takes the
    /// decoder's next output once none are pending. Returns whether anything happened.
    func advanceAudio(_ audio: Decoder, state audioState: inout AudioState) throws(Failure) -> Bool {
        var progressed = false
        if audioOutput.withLock({ $0 }) == nil, audioState.stretch != nil {
            makeAudioOutput(&audioState)
        }

        audioOutput.reopenIfDisconnected(isPlaying: { isRunning })
        let output = audioOutput.withLock { $0 }
        if let output, output.writeWhatFits(of: &audioState.pending) {
            progressed = true
        }

        if audioState.pending.isEmpty, !audio.outputEnded {
            var bufferInfo = AMediaCodecBufferInfo()
            let index = AMediaCodec_dequeueOutputBuffer(audio.codec, &bufferInfo, 0)
            if index >= 0 {
                try decodeAudio(audio, index: Int(index), bufferInfo, state: &audioState)
                progressed = true
            } else if
                index == Int(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED),
                let format = AMediaCodec_getOutputFormat(audio.codec)
            {
                audioState.channelCount = mediaFormatInteger(format, AMEDIAFORMAT_KEY_CHANNEL_COUNT) ?? 2
                audioState.sampleRate = mediaFormatInteger(format, AMEDIAFORMAT_KEY_SAMPLE_RATE) ?? 44100
                let encoding = mediaFormatInteger(format, AMEDIAFORMAT_KEY_PCM_ENCODING) ?? PCMEncoding.int16.rawValue
                AMediaFormat_delete(format)

                guard let encoding = PCMEncoding(rawValue: encoding), audioState.channelCount >= 1 else {
                    throw .unsupportedAudioFormat
                }

                audioState.encoding = encoding

                if audioState.stretch?.sampleRate != audioState.sampleRate {
                    audioState.stretch = try makeTimeStretch(sampleRate: audioState.sampleRate)
                    audioOutput.withLock { $0 = nil }
                }

                progressed = true
            }
        }

        return progressed
    }

    private func makeTimeStretch(sampleRate: Int) throws(Failure) -> TimeStretch {
        guard var stretch = TimeStretch(channelCount: AudioOutput.channelCount, sampleRate: sampleRate) else {
            throw .unsupportedAudioFormat
        }

        stretch.speed = shared.withLock { $0.speed }
        return stretch
    }

    private func makeAudioOutput(_ state: inout AudioState) {
        guard let output = AudioOutput(sampleRate: state.sampleRate) else {
            return
        }

        output.volume = volume
        output.discard(startingAt: state.segmentStart, speed: state.stretch?.speed ?? 1)
        audioOutput.store(output, isPlaying: { isRunning })
    }

    /// Converts the decoded buffer at `index` to stereo float, drops what precedes a seek's target, and stretches it.
    private func decodeAudio(
        _ audio: Decoder,
        index: Int,
        _ bufferInfo: AMediaCodecBufferInfo,
        state: inout AudioState
    ) throws(Failure) {
        defer { _ = AMediaCodec_releaseOutputBuffer(audio.codec, index, false) }

        if bufferInfo.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0 {
            audio.outputEnded = true
        }

        var capacity = 0
        guard bufferInfo.size > 0, let buffer = AMediaCodec_getOutputBuffer(audio.codec, index, &capacity) else {
            return
        }

        if !decodedBytesFit(offset: Int(bufferInfo.offset), byteCount: Int(bufferInfo.size), capacity: capacity) {
            throw .decoderOutputOutOfBounds
        }

        if state.stretch == nil {
            state.stretch = try makeTimeStretch(sampleRate: state.sampleRate)
        }

        let bytesPerSample = state.encoding == .float ? 4 : 2
        let channelCount = state.channelCount
        let frameCount = Int(bufferInfo.size) / (bytesPerSample * channelCount)
        let start = UnsafeRawPointer(buffer + Int(bufferInfo.offset))

        let decodedMicroseconds = Int64(frameCount) * 1_000_000 / Int64(state.sampleRate)
        audio.decodedUpTo = bufferInfo.presentationTimeUs.saturatingAdding(decodedMicroseconds)

        var firstFrame = 0
        if let trimBefore = state.trimBefore {
            let microsecondsBefore = trimBefore.saturatingSubtracting(bufferInfo.presentationTimeUs)
            let framesBefore = microsecondsBefore.saturatingMultiplied(by: Int64(state.sampleRate)) / 1_000_000
            if framesBefore >= Int64(frameCount) {
                return
            }

            firstFrame = Int(max(framesBefore, 0))
            state.trimBefore = nil
        }

        let frames = firstFrame ..< frameCount
        let stereo = stereoSamples(ofPCM: start, frames: frames, channelCount: channelCount, encoding: state.encoding)
        state.pending = stereo.withUnsafeBufferPointer { state.stretch?.process($0) } ?? []
    }
}
#endif
