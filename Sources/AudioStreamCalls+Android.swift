#if os(Android)
import CAndroidMedia

/// The calls an `AudioOutput` makes on its stream.
///
/// The app makes AAudio's. Tests pass others to see how the output uses its stream.
struct AudioStreamCalls: Sendable {
    let open: @Sendable (_ output: AudioOutput) -> OpaquePointer?
    let close: @Sendable (_ stream: OpaquePointer) -> Void
    let requestStart: @Sendable (_ stream: OpaquePointer) -> Void
    let requestPause: @Sendable (_ stream: OpaquePointer) -> Void
    /// The frame presented last and when, in nanoseconds of `CLOCK_MONOTONIC`, or nil before there is one.
    let timestamp: @Sendable (_ stream: OpaquePointer) -> (frame: Int64, nanoseconds: Int64)?

    static let aaudio = AudioStreamCalls(
        open: { openAAudioStream(for: $0) },
        close: { _ = AAudioStream_close($0) },
        requestStart: { _ = AAudioStream_requestStart($0) },
        requestPause: { _ = AAudioStream_requestPause($0) },
        timestamp: { stream in
            var frame: Int64 = 0
            var nanoseconds: Int64 = 0
            let result = AAudioStream_getTimestamp(stream, CLOCK_MONOTONIC, &frame, &nanoseconds)
            return result == AAUDIO_OK ? (frame, nanoseconds) : nil
        }
    )
}

/// A stereo float stream for media at `output`'s sample rate, which `output` renders into.
private func openAAudioStream(for output: AudioOutput) -> OpaquePointer? {
    var builder: OpaquePointer?
    guard AAudio_createStreamBuilder(&builder) == AAUDIO_OK, let builder else {
        return nil
    }

    defer { AAudioStreamBuilder_delete(builder) }

    AAudioStreamBuilder_setFormat(builder, aaudio_format_t(AAUDIO_FORMAT_PCM_FLOAT))
    AAudioStreamBuilder_setChannelCount(builder, Int32(AudioOutput.channelCount))
    AAudioStreamBuilder_setSampleRate(builder, Int32(clamping: output.sampleRate))
    AAudioStreamBuilder_setSharingMode(builder, aaudio_sharing_mode_t(AAUDIO_SHARING_MODE_SHARED))
    AAudioStreamBuilder_setUsage(builder, aaudio_usage_t(AAUDIO_USAGE_MEDIA))
    AAudioStreamBuilder_setContentType(builder, aaudio_content_type_t(AAUDIO_CONTENT_TYPE_MOVIE))

    let context = Unmanaged.passUnretained(output).toOpaque()
    AAudioStreamBuilder_setDataCallback(
        builder,
        { _, context, audioData, frameCount in
            guard let context else {
                return aaudio_data_callback_result_t(AAUDIO_CALLBACK_RESULT_CONTINUE)
            }

            let output = Unmanaged<AudioOutput>.fromOpaque(context).takeUnretainedValue()
            output.render(into: audioData.assumingMemoryBound(to: Float.self), frameCount: max(Int(frameCount), 0))
            return aaudio_data_callback_result_t(AAUDIO_CALLBACK_RESULT_CONTINUE)
        },
        context
    )

    AAudioStreamBuilder_setErrorCallback(
        builder,
        { _, context, _ in
            guard let context else {
                return
            }

            Unmanaged<AudioOutput>.fromOpaque(context).takeUnretainedValue().streamDidDisconnect()
        },
        context
    )

    var stream: OpaquePointer?
    guard AAudioStreamBuilder_openStream(builder, &stream) == AAUDIO_OK else {
        return nil
    }

    return stream
}
#endif
