#if os(Android)
import CAndroidMedia
import Synchronization

/// Stereo float audio played through AAudio from a ring buffer the decoder fills, which also tells the media time being
/// heard: frames are mapped to media times by segments (a start in the ring, its media time and speed), and the frame being
/// presented comes from the stream's timestamp.
final class AudioOutput: @unchecked Sendable {
    static let channelCount = 2
    let sampleRate: Int
    let capacity: Int

    private var stream: OpaquePointer?
    private let ring: UnsafeMutablePointer<Float>
    /// Absolute frame indices into the ring: written up to, read up to, and to skip to before reading on.
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)
    private let discardBefore = Atomic<Int>(0)
    /// The stream's frame (`first`) at which the ring frame `second` was output, set where output resumes after a gap.
    private let anchor = Atomic<WordPair>(WordPair(first: 0, second: 0))
    private let volumeBits = Atomic<UInt32>(Float(1).bitPattern)
    private let isDisconnectedFlag = Atomic<Bool>(false)

    /// Only the callback's: frames handed to the stream, and whether the last callback ran out of ring.
    private var outputFrames = 0
    private var needsAnchor = true

    private struct Segment {
        var ringStart: Int
        var microseconds: Int64
        var speed: Double
    }
    private let segments = Mutex<[Segment]>([Segment(ringStart: 0, microseconds: 0, speed: 1)])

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
        guard AAudio_createStreamBuilder(&builder) == AAUDIO_OK, let builder else { return false }
        defer { AAudioStreamBuilder_delete(builder) }
        AAudioStreamBuilder_setFormat(builder, aaudio_format_t(AAUDIO_FORMAT_PCM_FLOAT))
        AAudioStreamBuilder_setChannelCount(builder, Int32(Self.channelCount))
        AAudioStreamBuilder_setSampleRate(builder, Int32(sampleRate))
        AAudioStreamBuilder_setSharingMode(builder, aaudio_sharing_mode_t(AAUDIO_SHARING_MODE_SHARED))
        AAudioStreamBuilder_setUsage(builder, aaudio_usage_t(AAUDIO_USAGE_MEDIA))
        AAudioStreamBuilder_setContentType(builder, aaudio_content_type_t(AAUDIO_CONTENT_TYPE_MOVIE))
        let context = Unmanaged.passUnretained(self).toOpaque()
        AAudioStreamBuilder_setDataCallback(builder, { _, context, audioData, frameCount in
            guard let context else { return aaudio_data_callback_result_t(AAUDIO_CALLBACK_RESULT_CONTINUE) }
            Unmanaged<AudioOutput>.fromOpaque(context).takeUnretainedValue()
                .render(into: audioData.assumingMemoryBound(to: Float.self), frameCount: Int(frameCount))
            return aaudio_data_callback_result_t(AAUDIO_CALLBACK_RESULT_CONTINUE)
        }, context)
        AAudioStreamBuilder_setErrorCallback(builder, { _, context, _ in
            guard let context else { return }
            Unmanaged<AudioOutput>.fromOpaque(context).takeUnretainedValue().isDisconnectedFlag.store(true, ordering: .relaxed)
        }, context)
        var stream: OpaquePointer?
        guard AAudioStreamBuilder_openStream(builder, &stream) == AAUDIO_OK, let stream else { return false }
        self.stream = stream
        return true
    }

    private func closeStream() {
        guard let stream else { return }
        AAudioStream_close(stream)
        self.stream = nil
    }

    /// The device went away (headphones unplugged): the stream must be made again with `reopen`.
    var isDisconnected: Bool { isDisconnectedFlag.load(ordering: .relaxed) }

    /// A new stream on the current device, playing on when `isPlaying`.
    func reopen(isPlaying: Bool) {
        closeStream()
        isDisconnectedFlag.store(false, ordering: .relaxed)
        outputFrames = 0
        needsAnchor = true
        guard openStream() else { return }
        if isPlaying { start() }
    }

    func start() {
        guard let stream else { return }
        _ = AAudioStream_requestStart(stream)
    }

    func pause() {
        guard let stream else { return }
        _ = AAudioStream_requestPause(stream)
    }

    var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }
        set { volumeBits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    // MARK: Decoder side

    /// Frames the ring can take now.
    var freeFrames: Int { capacity - bufferedFrames }

    /// Frames written and not yet played (nor discarded).
    var bufferedFrames: Int {
        writeIndex.load(ordering: .relaxed) - max(readIndex.load(ordering: .acquiring), discardBefore.load(ordering: .relaxed))
    }

    /// Appends interleaved stereo `samples`; the caller checks `freeFrames` first.
    func write(_ samples: UnsafeBufferPointer<Float>) {
        let frames = samples.count / Self.channelCount
        var index = writeIndex.load(ordering: .relaxed)
        var source = 0
        while source < frames {
            let position = index % capacity
            let run = min(frames - source, capacity - position)
            (ring + position * Self.channelCount).update(
                from: samples.baseAddress! + source * Self.channelCount, count: run * Self.channelCount)
            source += run
            index += run
        }
        writeIndex.store(index, ordering: .releasing)
    }

    /// Drops everything written: what is written next starts at `microseconds`, played at `speed`.
    func discard(startingAt microseconds: Int64, speed: Double) {
        let start = writeIndex.load(ordering: .relaxed)
        segments.withLock { $0 = [Segment(ringStart: start, microseconds: microseconds, speed: speed)] }
        discardBefore.store(start, ordering: .releasing)
    }

    /// What is written next plays at `speed`.
    func changeSpeed(to speed: Double) {
        let start = writeIndex.load(ordering: .relaxed)
        segments.withLock { segments in
            let microseconds = Self.microseconds(at: start, in: segments, sampleRate: sampleRate)
            segments.removeAll { $0.ringStart >= start }
            segments.append(Segment(ringStart: start, microseconds: microseconds, speed: speed))
        }
    }

    /// The media time of the next frame written.
    var writtenMicroseconds: Int64 {
        let index = writeIndex.load(ordering: .relaxed)
        return segments.withLock { Self.microseconds(at: index, in: $0, sampleRate: sampleRate) }
    }

    private static func microseconds(at ringIndex: Int, in segments: [Segment], sampleRate: Int) -> Int64 {
        let segment = segments.last { $0.ringStart <= ringIndex } ?? segments[0]
        let frames = max(ringIndex - segment.ringStart, 0)
        return segment.microseconds + Int64(Double(frames) * 1_000_000 * segment.speed / Double(sampleRate))
    }

    // MARK: Clock

    /// The media time heard at `nanoseconds` (`CLOCK_MONOTONIC`), or nil before the stream reports a timestamp.
    func presentedMicroseconds(at nanoseconds: Int64) -> Int64? {
        guard let stream else { return nil }
        var presentedFrame: Int64 = 0
        var presentedAt: Int64 = 0
        guard AAudioStream_getTimestamp(stream, CLOCK_MONOTONIC, &presentedFrame, &presentedAt) == AAUDIO_OK else { return nil }
        let anchor = anchor.load(ordering: .acquiring)
        let read = readIndex.load(ordering: .acquiring)
        let anchoredRingIndex = Int(anchor.second) + max(Int(presentedFrame) - Int(anchor.first), 0)
        let ringIndex = min(anchoredRingIndex, read)
        return segments.withLock { segments in
            let presented = Self.microseconds(at: ringIndex, in: segments, sampleRate: sampleRate)
            let readUpTo = Self.microseconds(at: read, in: segments, sampleRate: sampleRate)
            let speed = (segments.last { $0.ringStart <= ringIndex } ?? segments[0]).speed
            let sincePresented = ringIndex < read ? Double(nanoseconds - presentedAt) / 1000 * speed : 0
            return min(presented + Int64(max(sincePresented, 0)), readUpTo)
        }
    }

    // MARK: Callback

    private func render(into output: UnsafeMutablePointer<Float>, frameCount: Int) {
        var read = readIndex.load(ordering: .relaxed)
        let discard = discardBefore.load(ordering: .acquiring)
        if read < discard {
            read = discard
            needsAnchor = true
        }
        let available = writeIndex.load(ordering: .acquiring) - read
        let frames = max(0, min(available, frameCount))
        if frames > 0, needsAnchor {
            anchor.store(WordPair(first: UInt(outputFrames), second: UInt(read)), ordering: .releasing)
            needsAnchor = false
        }
        let gain = volume
        var copied = 0
        while copied < frames {
            let position = (read + copied) % capacity
            let run = min(frames - copied, capacity - position)
            let source = ring + position * Self.channelCount
            let destination = output + copied * Self.channelCount
            for sample in 0 ..< run * Self.channelCount { destination[sample] = source[sample] * gain }
            copied += run
        }
        if frames < frameCount {
            (output + frames * Self.channelCount).update(repeating: 0, count: (frameCount - frames) * Self.channelCount)
            needsAnchor = true
        }
        readIndex.store(read + frames, ordering: .releasing)
        outputFrames += frameCount
    }
}
#endif
