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
final class MediaPlayback: Sendable {
    /// Called on the main thread once the decoders are made.
    @MainActor var onReady: (() -> Void)?
    /// Called on the main thread when a video frame is in the image reader.
    @MainActor var onFrame: (() -> Void)?
    /// Called on the main thread when waiting for data starts or stops.
    @MainActor var onWaitingChange: ((Bool) -> Void)?
    /// Called on the main thread when the end is reached.
    @MainActor var onEnd: (() -> Void)?
    @MainActor var onFailure: (() -> Void)?
    /// Called on the main thread once the video track's size is known.
    @MainActor var onVideoSize: ((CGSize) -> Void)?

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

        var videoFormat: MediaFormat?
        var audioFormat: MediaFormat?
        var hasAudio = false
        /// The longest track's duration, as the file states it.
        var durationMicroseconds: Int64 = 0
        var formatsAreKnown = false

        var imageReader: VideoImageReader?
        var videoColor = VideoColor()
        /// The newest frame copied from the video decoder's output, until the layer takes it.
        var copiedFrame: VideoPlanes?
        /// The pixels of a frame the layer has uploaded, which the next copy reuses.
        var recycledPixels: [UInt8]?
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

    /// Takes the newest frame copied from the video decoder's output, if one came since the last was taken.
    func takeCopiedFrame() -> VideoPlanes? {
        shared.withLock { $0.copiedFrame.take() }
    }

    /// Hands the pixels of a copied frame back once the layer has uploaded them, so the next copy allocates nothing.
    func recycle(_ frame: VideoPlanes) {
        shared.withLock { $0.recycledPixels = frame.pixels }
    }

    /// Whether the GPU driver imports hardware buffers through MediaTek's `libgpu_aux`.
    ///
    /// On these drivers, decoder buffers shared with the GPU crash in the driver: in `gralloc_extra_query` during an
    /// import, and in a double `close` when an import is destroyed or the decoder's buffer queue frees a buffer.
    /// Flutter's importer crashes there too: https://github.com/flutter/flutter/issues/176779. So their decoders
    /// render no surface, and their frames are copied from the decoder's output buffers instead.
    static let videoFramesAreCopied: Bool = {
        let paths: [String] = ["/vendor/lib64/libgpu_aux.so", "/vendor/lib/libgpu_aux.so"]
        let isPresent = paths.contains { access($0, F_OK) == 0 }
        if isPresent {
            print("Video frames: the GPU driver imports through libgpu_aux, so frames are copied from the decoder")
        }

        return isPresent
    }()

    /// The color signaling of the decoded video.
    var videoColor: VideoColor { shared.withLock { $0.videoColor } }
}
#endif
