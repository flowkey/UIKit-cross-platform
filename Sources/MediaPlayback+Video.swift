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
                    video.pendingOutput = (Int(index), bufferInfo.presentationTimeUs, Int(bufferInfo.offset))
                    video.decodedUpTo = max(video.decodedUpTo, bufferInfo.presentationTimeUs)
                }

                progressed = true
            } else if
                index == Int(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED),
                let format = AMediaCodec_getOutputFormat(video.codec)
            {
                let fullRange = 1 // `MediaFormat.COLOR_RANGE_FULL`
                let standard = mediaFormatInteger(format, MediaFormatKey.colorStandard)
                let color = VideoColor(
                    isFullRange: mediaFormatInteger(format, MediaFormatKey.colorRange) == fullRange,
                    matrixCoefficients: standard.flatMap(matrixCoefficients(ofStandard:))
                )

                if !video.rendersToWindow {
                    video.copiedLayout = VideoPlanes.Layout(of: format)
                }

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

                releaseOutput(pending, of: video, shows: use != .drop)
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
                    releaseOutput(pending, of: video, shows: !isLate)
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

    /// Releases a pending output buffer, showing its frame when `shows`: rendered to the image reader, or copied for
    /// the layer where the decoder has no surface.
    private func releaseOutput(
        _ output: (index: Int, microseconds: Int64, byteOffset: Int),
        of video: Decoder,
        shows: Bool
    ) {
        if shows, !video.rendersToWindow, let frame = copyFrame(output, of: video) {
            shared.withLock { $0.copiedFrame = frame }
            onMain { $0.onFrame?() }
        }

        _ = AMediaCodec_releaseOutputBuffer(video.codec, output.index, shows && video.rendersToWindow)
    }

    private func copyFrame(
        _ output: (index: Int, microseconds: Int64, byteOffset: Int),
        of video: Decoder
    ) -> VideoPlanes? {
        var capacity = 0
        guard
            let layout = video.copiedLayout,
            let buffer = AMediaCodec_getOutputBuffer(video.codec, output.index, &capacity),
            output.byteOffset >= 0,
            output.byteOffset <= capacity
        else {
            return nil
        }

        let data = UnsafeBufferPointer(start: buffer + output.byteOffset, count: capacity - output.byteOffset)
        return VideoPlanes(copying: data, layout: layout)
    }
}
#endif
