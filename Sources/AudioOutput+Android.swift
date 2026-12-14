#if os(Android)
import CAndroidMedia
import Synchronization

/// Stereo float audio played through AAudio from a ring buffer the decoder fills.
///
/// It also tells the media time being heard. Segments map ring frames to media times.
/// Each segment has a start in the ring, its media time and its speed.
/// The frame being presented comes from the stream's timestamp.
///
/// The class is `@unchecked Sendable` because its one unsynchronized value is `ring`, which the decoding thread writes
/// and the stream's callback reads: each moves its index with release ordering after its accesses, and loads the other's
/// with acquire ordering before them. Everything else is a `let`, an `Atomic` or behind a `Mutex`.
final class AudioOutput: @unchecked Sendable {
    static let channelCount = 2
    let sampleRate: Int
    let capacity: Int
    let ring: UnsafeMutablePointer<Float>

    let streamCalls: AudioStreamCalls
    private let stream = Mutex<OpaquePointer?>(nil)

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

    /// Frames handed to the stream. The callback uses it, and `reopen` resets it while no stream is open.
    let outputFrames = Atomic<Int>(0)
    /// Whether the last callback ran out of ring. The callback uses it, and `reopen` resets it while no stream is open.
    let needsAnchor = Atomic<Bool>(true)

    struct Segment {
        var ringStart: Int
        var microseconds: Int64
        var speed: Double
    }

    /// The segments in ring order. The first also covers the frames before its start.
    struct Segments {
        var first: Segment
        var later: [Segment]

        func segment(containing ringIndex: Int) -> Segment { later.last(where: { $0.ringStart <= ringIndex }) ?? first }
    }

    let segments = Mutex(Segments(first: Segment(ringStart: 0, microseconds: 0, speed: 1), later: []))

    /// The app always plays through AAudio, so `streamCalls` has a default. Only tests pass other calls.
    init?(sampleRate: Int, streamCalls: AudioStreamCalls = .aaudio) {
        // The ring holds half a second, and AAudio takes the rate as an `Int32`.
        guard sampleRate >= 2, sampleRate <= Int(Int32.max) else {
            return nil
        }

        self.sampleRate = sampleRate
        self.streamCalls = streamCalls
        capacity = sampleRate / 2
        ring = .allocate(capacity: capacity * Self.channelCount)

        guard openStream() else {
            return nil
        }
    }

    deinit {
        closeStream()
        ring.deallocate()
    }

    private func openStream() -> Bool {
        stream.withLock { stream in
            stream = streamCalls.open(self)
            return stream != nil
        }
    }

    private func closeStream() {
        stream.withLock { stream in
            if let stream {
                streamCalls.close(stream)
            }

            stream = nil
        }
    }

    /// Marks the stream's device as gone. AAudio's error callback calls it.
    func streamDidDisconnect() {
        isDisconnectedFlag.store(true, ordering: .relaxed)
    }

    /// Whether the device went away, as when headphones are unplugged. `reopen` makes the stream again.
    var isDisconnected: Bool { isDisconnectedFlag.load(ordering: .relaxed) }

    /// Opens a stream on the current device, playing on when `isPlaying`.
    func reopen(isPlaying: Bool) {
        closeStream()
        isDisconnectedFlag.store(false, ordering: .relaxed)
        outputFrames.store(0, ordering: .relaxed)
        needsAnchor.store(true, ordering: .relaxed)

        guard openStream() else {
            return
        }

        if isPlaying {
            start()
        }
    }

    func start() {
        stream.withLock { $0.map(streamCalls.requestStart) }
    }

    func pause() {
        stream.withLock { $0.map(streamCalls.requestPause) }
    }

    /// The frame the stream presented last and when, in nanoseconds of `CLOCK_MONOTONIC`, or nil before there is one.
    var streamTimestamp: (frame: Int64, nanoseconds: Int64)? {
        stream.withLock { $0.flatMap(streamCalls.timestamp) }
    }

    var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }
        set { volumeBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
}
#endif
