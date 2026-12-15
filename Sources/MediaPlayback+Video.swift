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
                } else if Self.videoFramesAreCopied {
                    // Copied as it is dequeued rather than when it is due, so the copy doesn't make it late.
                    let frame = video.copiedLayout.flatMap { layout in
                        VideoPlanes(
                            output: Int(index),
                            of: video.codec,
                            byteOffset: Int(bufferInfo.offset),
                            layout: layout,
                            reusing: shared.withLock { $0.recycledPixels.take() } ?? []
                        )
                    }

                    _ = AMediaCodec_releaseOutputBuffer(video.codec, Int(index), false)
                    video.pendingOutput = (nil, bufferInfo.presentationTimeUs, frame)
                    video.decodedUpTo = max(video.decodedUpTo, bufferInfo.presentationTimeUs)
                } else {
                    video.pendingOutput = (Int(index), bufferInfo.presentationTimeUs, nil)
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

                if Self.videoFramesAreCopied {
                    video.copiedLayout = VideoPlanes.Layout(of: format)
                    if video.copiedLayout == nil {
                        print("Video frames: the decoder's output format has no 8-bit YUV 4:2:0 layout to copy")
                    }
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

                releasePendingOutput(of: video, shows: use != .drop)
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
                    releasePendingOutput(of: video, shows: !isLate)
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

    /// Releases the pending output, showing its frame when `shows`: rendered to the image reader, or handed to the
    /// layer where frames are copied.
    private func releasePendingOutput(of video: Decoder, shows: Bool) {
        guard let output = video.pendingOutput else {
            return
        }

        video.pendingOutput = nil
        if let index = output.index {
            _ = AMediaCodec_releaseOutputBuffer(video.codec, index, shows)
        } else if shows, let frame = output.copiedFrame {
            shared.withLock { $0.copiedFrame = frame }
            onMain { $0.onFrame?() }
        }
    }
}
#endif
