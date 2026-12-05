#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

extension MediaPlayback {
    /// Takes the video decoder's next output and shows, drops or keeps it by the clock.
    ///
    /// Frames before a seek's target are shown only on the way from `shownFrame` toward it, as `seekFrameUse` decides.
    /// `waitMicroseconds` shrinks to the time until a kept frame is due. Returns whether anything happened.
    func advanceVideo(
        _ video: Decoder,
        seekTarget videoSeekTarget: inout (microseconds: Int64, tolerance: Int64)?,
        shownFrame: inout Int64?,
        waitMicroseconds: inout Int64
    ) -> Bool {
        var progressed = false
        if video.pendingOutput == nil, !video.outputEnded, !video.isStalled() {
            var bufferInfo = AMediaCodecBufferInfo()
            let index = AMediaCodec_dequeueOutputBuffer(video.codec, &bufferInfo, 0)
            if index >= 0 {
                video.hasOutput = true
                if bufferInfo.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0 {
                    video.outputEnded = true
                    _ = AMediaCodec_releaseOutputBuffer(video.codec, Int(index), false)
                } else {
                    video.pendingOutput = (Int(index), bufferInfo.presentationTimeUs)
                    video.decodedUpTo = max(video.decodedUpTo, bufferInfo.presentationTimeUs)
                }

                progressed = true
            } else if
                index == Int(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED),
                let format = AMediaCodec_getOutputFormat(video.codec)
            {
                let fullRange = 1 // `MediaFormat.COLOR_RANGE_FULL`
                let standard = mediaFormatInteger(format, AMEDIAFORMAT_KEY_COLOR_STANDARD)
                let color = VideoColor(
                    isFullRange: mediaFormatInteger(format, AMEDIAFORMAT_KEY_COLOR_RANGE) == fullRange,
                    matrixCoefficients: standard.flatMap(matrixCoefficients(ofStandard:))
                )

                AMediaFormat_delete(format)
                video.hasOutput = true
                shared.withLock { $0.videoColor = color }
                progressed = true
            }
        }

        if let pending = video.pendingOutput {
            if let target = videoSeekTarget {
                let use = seekFrameUse(
                    frame: pending.microseconds,
                    shownFrame: shownFrame,
                    target: target.microseconds,
                    tolerance: target.tolerance
                )

                _ = AMediaCodec_releaseOutputBuffer(video.codec, pending.index, use != .drop)
                video.pendingOutput = nil
                if use != .drop {
                    shownFrame = pending.microseconds
                }

                if use == .showAndEndSeek {
                    videoSeekTarget = nil
                    endClockSeek(to: target.microseconds)
                }

                progressed = true
            } else if isRunning {
                let now = currentMicroseconds()
                if pending.microseconds <= now.saturatingAdding(4_000) {
                    // A frame more than a few frames late is dropped instead of shown.
                    let isLate = pending.microseconds < now.saturatingSubtracting(70_000)
                    _ = AMediaCodec_releaseOutputBuffer(video.codec, pending.index, !isLate)
                    video.pendingOutput = nil
                    if !isLate {
                        shownFrame = pending.microseconds
                    }

                    progressed = true
                } else {
                    waitMicroseconds = min(waitMicroseconds, pending.microseconds.saturatingSubtracting(now))
                }
            }
        } else if video.outputEnded, let target = videoSeekTarget {
            videoSeekTarget = nil
            endClockSeek(to: target.microseconds)
        }

        return progressed
    }
}
#endif
