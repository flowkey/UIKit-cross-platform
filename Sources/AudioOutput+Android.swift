#if os(Android)
import CAndroidMedia
import Synchronization

/// Stereo float audio played through AAudio from a ring buffer the decoder fills.
///
/// It also tells the media time being heard. Segments map ring frames to media times: each has a start in the ring, its
/// media time and its speed. The frame being presented comes from the stream's timestamp.
final class AudioOutput: @unchecked Sendable {
    static let channelCount = 2
    let sampleRate: Int
    let capacity: Int

    var stream: OpaquePointer?
    let ring: UnsafeMutablePointer<Float>

    /// The absolute ring frame written up to.
    let writeIndex = Atomic<Int>(0)
    /// The absolute ring frame read up to.
    let readIndex = Atomic<Int>(0)
    /// The absolute ring frame to skip to before reading on.
    let discardBefore = Atomic<Int>(0)

    /// The stream's frame (`first`) at which the ring frame `second` was output.
    ///
    /// It is set where output resumes after a gap.
    let anchor = Atomic<WordPair>(WordPair(first: 0, second: 0))
    let volumeBits = Atomic<UInt32>(Float(1).bitPattern)
    private let isDisconnectedFlag = Atomic<Bool>(false)

    /// Frames handed to the stream. Only the callback uses it.
    var outputFrames = 0
    /// Whether the last callback ran out of ring. Only the callback uses it.
    var needsAnchor = true

    struct Segment {
        var ringStart: Int
        var microseconds: Int64
        var speed: Double
    }

    let segments = Mutex<[Segment]>([Segment(ringStart: 0, microseconds: 0, speed: 1)])

    init?(sampleRate: Int) {
        self.sampleRate = sampleRate
        capacity = sampleRate / 2
        ring = .allocate(capacity: capacity * Self.channelCount)

        guard openStream() else {
            ring.deallocate()
            return nil
        }
    }

    deinit {
        closeStream()
        ring.deallocate()
    }

    private func openStream() -> Bool {
        var builder: OpaquePointer?
        guard AAudio_createStreamBuilder(&builder) == AAUDIO_OK, let builder else {
            return false
        }

        defer { AAudioStreamBuilder_delete(builder) }

        AAudioStreamBuilder_setFormat(builder, aaudio_format_t(AAUDIO_FORMAT_PCM_FLOAT))
        AAudioStreamBuilder_setChannelCount(builder, Int32(Self.channelCount))
        AAudioStreamBuilder_setSampleRate(builder, Int32(sampleRate))
        AAudioStreamBuilder_setSharingMode(builder, aaudio_sharing_mode_t(AAUDIO_SHARING_MODE_SHARED))
        AAudioStreamBuilder_setUsage(builder, aaudio_usage_t(AAUDIO_USAGE_MEDIA))
        AAudioStreamBuilder_setContentType(builder, aaudio_content_type_t(AAUDIO_CONTENT_TYPE_MOVIE))

        let context = Unmanaged.passUnretained(self).toOpaque()
        AAudioStreamBuilder_setDataCallback(
            builder,
            { _, context, audioData, frameCount in
                guard let context else {
                    return aaudio_data_callback_result_t(AAUDIO_CALLBACK_RESULT_CONTINUE)
                }

                let output = Unmanaged<AudioOutput>.fromOpaque(context).takeUnretainedValue()
                output.render(into: audioData.assumingMemoryBound(to: Float.self), frameCount: Int(frameCount))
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

                let output = Unmanaged<AudioOutput>.fromOpaque(context).takeUnretainedValue()
                output.isDisconnectedFlag.store(true, ordering: .relaxed)
            },
            context
        )

        var stream: OpaquePointer?
        guard AAudioStreamBuilder_openStream(builder, &stream) == AAUDIO_OK, let stream else {
            return false
        }

        self.stream = stream
        return true
    }

    private func closeStream() {
        guard let stream else {
            return
        }

        AAudioStream_close(stream)
        self.stream = nil
    }

    /// Whether the device went away, as when headphones are unplugged. `reopen` makes the stream again.
    var isDisconnected: Bool { isDisconnectedFlag.load(ordering: .relaxed) }

    /// Opens a stream on the current device, playing on when `isPlaying`.
    func reopen(isPlaying: Bool) {
        closeStream()
        isDisconnectedFlag.store(false, ordering: .relaxed)
        outputFrames = 0
        needsAnchor = true

        guard openStream() else {
            return
        }

        if isPlaying {
            start()
        }
    }

    func start() {
        guard let stream else {
            return
        }

        _ = AAudioStream_requestStart(stream)
    }

    func pause() {
        guard let stream else {
            return
        }

        _ = AAudioStream_requestPause(stream)
    }

    var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }
        set { volumeBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
}
#endif
