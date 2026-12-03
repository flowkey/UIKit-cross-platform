#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    /// Moves decoded audio on to the output.
    ///
    /// It makes or reopens the output when needed, writes the pending samples once they fit, and takes the decoder's
    /// next output. Returns whether anything happened.
    func advanceAudio(_ audio: Decoder, state audioState: inout AudioState) -> Bool {
        var progressed = false
        if audioOutput.withLock({ $0 }) == nil, audioState.stretch != nil {
            makeAudioOutput(&audioState)
        }

        let output = audioOutput.withLock { $0 }
        if let output, output.isDisconnected {
            output.reopen(isPlaying: isRunning)
        }

        if
            !audioState.pending.isEmpty,
            let output,
            output.freeFrames * AudioOutput.channelCount >= audioState.pending.count
        {
            audioState.pending.withUnsafeBufferPointer { output.write($0) }
            audioState.pending.removeAll(keepingCapacity: true)
            progressed = true
        }

        if audioState.pending.isEmpty, !audio.outputEnded {
            var bufferInfo = AMediaCodecBufferInfo()
            let index = AMediaCodec_dequeueOutputBuffer(audio.codec, &bufferInfo, 0)
            if index >= 0 {
                decodeAudio(audio, index: Int(index), info: bufferInfo, state: &audioState)
                progressed = true
            } else if
                index == Int(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED),
                let format = AMediaCodec_getOutputFormat(audio.codec)
            {
                audioState.channelCount = mediaFormatInteger(format, AMEDIAFORMAT_KEY_CHANNEL_COUNT) ?? 2
                audioState.sampleRate = mediaFormatInteger(format, AMEDIAFORMAT_KEY_SAMPLE_RATE) ?? 44100
                audioState.isFloat = mediaFormatInteger(format, AMEDIAFORMAT_KEY_PCM_ENCODING) == 4
                AMediaFormat_delete(format)

                if audioState.stretch?.sampleRate != audioState.sampleRate {
                    audioState.stretch = TimeStretch(
                        channelCount: AudioOutput.channelCount,
                        sampleRate: audioState.sampleRate
                    )

                    audioState.stretch?.speed = shared.withLock { $0.speed }
                    audioOutput.withLock { $0 = nil }
                }

                progressed = true
            }
        }

        return progressed
    }

    private func makeAudioOutput(_ state: inout AudioState) {
        guard let output = AudioOutput(sampleRate: state.sampleRate) else {
            return
        }

        output.volume = volume
        output.discard(startingAt: state.segmentStart, speed: state.stretch?.speed ?? 1)
        if isRunning {
            output.start()
        }

        audioOutput.withLock { $0 = output }
    }

    /// Converts the decoded buffer at `index` to stereo float, drops what precedes a seek's target, and stretches it.
    private func decodeAudio(_ audio: Decoder, index: Int, info: AMediaCodecBufferInfo, state: inout AudioState) {
        defer { _ = AMediaCodec_releaseOutputBuffer(audio.codec, index, false) }

        if info.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0 {
            audio.outputEnded = true
        }

        var capacity = 0
        guard info.size > 0, let buffer = AMediaCodec_getOutputBuffer(audio.codec, index, &capacity) else {
            return
        }

        if state.stretch == nil {
            state.stretch = TimeStretch(channelCount: AudioOutput.channelCount, sampleRate: state.sampleRate)
            state.stretch?.speed = shared.withLock { $0.speed }
        }

        let bytesPerSample = state.isFloat ? 4 : 2
        let channelCount = max(state.channelCount, 1)
        let frameCount = Int(info.size) / (bytesPerSample * channelCount)
        let start = UnsafeRawPointer(buffer + Int(info.offset))
        let decodedMicroseconds = Int64(frameCount) * 1_000_000 / Int64(state.sampleRate)
        audio.decodedUpTo = info.presentationTimeUs + decodedMicroseconds

        var firstFrame = 0
        if let trimBefore = state.trimBefore {
            let framesBefore = (trimBefore - info.presentationTimeUs) * Int64(state.sampleRate) / 1_000_000
            if framesBefore >= Int64(frameCount) {
                return
            }

            firstFrame = Int(max(framesBefore, 0))
            state.trimBefore = nil
        }

        let isFloat = state.isFloat
        func sample(_ frame: Int, _ channel: Int) -> Float {
            let offset = frame * channelCount + min(channel, channelCount - 1)
            if isFloat {
                return start.load(fromByteOffset: offset * 4, as: Float.self)
            }

            return Float(start.load(fromByteOffset: offset * 2, as: Int16.self)) / 32768
        }

        var stereo = [Float](repeating: 0, count: (frameCount - firstFrame) * AudioOutput.channelCount)
        for frame in firstFrame ..< frameCount {
            stereo[(frame - firstFrame) * 2] = sample(frame, 0)
            stereo[(frame - firstFrame) * 2 + 1] = sample(frame, 1)
        }

        state.pending = stereo.withUnsafeBufferPointer { state.stretch!.process($0) }
    }
}
#endif
