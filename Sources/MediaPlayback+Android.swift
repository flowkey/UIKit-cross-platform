#if os(Android)
import Android
import CAndroidMedia
import Dispatch
import Synchronization

/// An `AImageReader` the video decoder renders into.
///
/// It is deleted once the decoder and every image taken from it are gone.
///
/// The class is `@unchecked Sendable` because every stored property is set once in `init`, and `AImageReader` locks
/// internally, so any thread may take its images.
final class VideoImageReader: @unchecked Sendable {
    let reader: OpaquePointer
    let window: OpaquePointer
    /// Called on a thread of the reader's once an image the decoder rendered is in the reader.
    private let onImage: @Sendable () -> Void

    init?(width: Int, height: Int, onImage: @escaping @Sendable () -> Void) {
        // Images the layer holds while the GPU reads them, plus the decoder's own.
        let maxImages: Int32 = 6
        let format = Int32(AIMAGE_FORMAT_PRIVATE.rawValue)
        let usage = UInt64(AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE.rawValue)

        var reader: OpaquePointer?
        guard
            let width = Int32(exactly: width),
            let height = Int32(exactly: height),
            AImageReader_newWithUsage(width, height, format, usage, maxImages, &reader) == AMEDIA_OK,
            let reader
        else {
            return nil
        }

        var window: OpaquePointer?
        guard AImageReader_getWindow(reader, &window) == AMEDIA_OK, let window else {
            AImageReader_delete(reader)
            return nil
        }

        self.reader = reader
        self.window = window
        self.onImage = onImage

        var listener = AImageReader_ImageListener()
        listener.context = Unmanaged.passUnretained(self).toOpaque()
        listener.onImageAvailable = { context, _ in
            guard let context else {
                return
            }

            Unmanaged<VideoImageReader>.fromOpaque(context).takeUnretainedValue().onImage()
        }

        guard AImageReader_setImageListener(reader, &listener) == AMEDIA_OK else {
            return nil
        }
    }

    deinit {
        AImageReader_delete(reader)
    }
}

/// Plays one media file.
///
/// A demuxing thread reads samples in file order into queues. It is the only place that waits on the network.
/// A decoding thread feeds the samples to MediaCodec and renders each video frame into a `VideoImageReader` when the
/// clock reaches it. It passes decoded audio through `TimeStretch` into an `AudioOutput`.
/// The clock is the audio being heard, or the monotonic clock in a file without audio.
final class MediaPlayback: @unchecked Sendable {
    /// Called on the main thread once the decoders are made.
    var onReady: (@MainActor () -> Void)?
    /// Called on the main thread when a video frame is in the image reader.
    var onFrame: (@MainActor () -> Void)?
    /// Called on the main thread when waiting for data starts or stops.
    var onWaitingChange: (@MainActor (Bool) -> Void)?
    /// Called on the main thread when the end is reached.
    var onEnd: (@MainActor () -> Void)?
    var onFailure: (@MainActor () -> Void)?
    /// Called on the main thread once the video track's size is known.
    var onVideoSize: (@MainActor (CGSize) -> Void)?

    /// Why decoding stopped, which fails the player.
    enum Failure: Error {
        case unsupportedAudioFormat
        case decoderOutputOutOfBounds
        case decoderInputTooLarge
    }

    struct Packet {
        var bytes: [UInt8]
        var microseconds: Int64
        var isEnd: Bool
        /// Whether decoding can start at this sample, a video keyframe.
        var isSync: Bool
        /// Whether this is a video frame no other frame refers to, which a seek may skip on its way to the target.
        var isDisposable = false
    }

    struct Shared {
        var isStopped = false
        /// Bumped by every seek that restarts demuxing. Packets of an older one are dropped.
        var generation = 0
        var demuxerSeek: Int64?

        var videoPackets: [Packet] = []
        var audioPackets: [Packet] = []
        var queuedBytes = 0

        var pendingSeek: (target: Int64, tolerance: Int64)?
        var speed: Double = 1
        var speedChanged = false

        var videoFormat: OpaquePointer?
        var audioFormat: OpaquePointer?
        var formatsAreKnown = false
        /// Owns the formats. The decoding thread keeps it until it ends, as it makes decoders from them.
        var extractor: MediaExtractor?

        var imageReader: VideoImageReader?
        var videoColor = VideoColor()
    }

    struct Clock {
        var isRunning = false
        var speed: Double = 1
        var anchorMicroseconds: Int64 = 0
        var anchorNanoseconds: Int64 = 0

        /// The target of a seek whose frame is not shown yet. It is the time reported meanwhile.
        var seekTarget: Int64?
        /// The time reported once playback reached the end, until the next seek.
        ///
        /// It is the file's duration, as AVFoundation reports, unless the clock already passed it.
        var endMicroseconds: Int64?
    }

    /// Makes the decoders. The app always makes MediaCodec's, so `init` has a default. Only tests pass another.
    let makeDecoder: @Sendable (_ format: OpaquePointer, _ window: OpaquePointer?) -> Decoder?
    let shared = Mutex(Shared())
    let clock = Mutex(Clock())

    let demuxWake = DispatchSemaphore(value: 0)
    let playbackWake = DispatchSemaphore(value: 0)

    let audioOutput = Mutex<AudioOutput?>(nil)
    let volumeBits = Atomic<UInt32>(Float(1).bitPattern)

    static let maximumQueuedBytes = 8 * 1024 * 1024

    init(
        source: MediaSource,
        makeDecoder: @escaping @Sendable (_ format: OpaquePointer, _ window: OpaquePointer?) -> Decoder? = {
            Decoder(format: $0, window: $1)
        }
    ) {
        self.makeDecoder = makeDecoder
        DispatchQueue(label: "org.uikit.MediaPlayback.demux").async { [self] in demuxLoop(source: source) }
        DispatchQueue(label: "org.uikit.MediaPlayback.decode").async { [self] in decodeLoop() }
    }

    /// Ends both threads. They release the decoders, the stream and the image reader as they finish.
    func stop() {
        shared.withLock { $0.isStopped = true }
        demuxWake.signal()
        playbackWake.signal()
    }

    var imageReader: VideoImageReader? { shared.withLock { $0.imageReader } }

    /// The color signaling of the decoded video.
    var videoColor: VideoColor { shared.withLock { $0.videoColor } }
}
#endif
