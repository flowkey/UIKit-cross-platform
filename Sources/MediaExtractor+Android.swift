#if os(Android)
internal import SDL
import CAndroidMedia
import JNI
import Synchronization

/// A media file's bytes, from `org.uikit.MediaReader`.
///
/// `MediaReader` is the disk cache in front of the network.
/// It is made on the main thread. Reads take a lock, so one runs at a time.
final class MediaReader: JNIObject {
    override static var className: String { "org.uikit.MediaReader" }

    /// The Kotlin reader's direct buffer, which a read copies from.
    ///
    /// It is `@unchecked Sendable` because the memory it points to is only touched under `state`'s lock.
    private struct DirectBuffer: @unchecked Sendable {
        let address: UnsafeMutableRawPointer
    }

    private struct State {
        var url = ""
        var buffer: DirectBuffer?
        /// 16 MB of the file, read 64 KB at a time. The Kotlin reader keeps none.
        var blocks = ReadBlocks(blockSize: 64 * 1024, maximumBlockCount: 256)
    }

    private let state = Mutex(State())

    var url: String { state.withLock { $0.url } }

    @MainActor
    convenience init(url: String) throws {
        try self.init(arguments: JavaSDLView(getSDLView()), url)
        let bufferObject = try jni.call("getBuffer", on: instance, returningObjectType: "java/nio/ByteBuffer")
        let buffer = jni.GetDirectBufferAddress(buffer: bufferObject).map(DirectBuffer.init)
        state.withLock {
            $0.url = url
            $0.buffer = buffer
        }
    }

    /// The file's size in bytes, or -1 while it is unknown.
    var size: Int64 {
        attachThreadUntilItExits()
        return (try? call("getSize") as JavaLong) ?? -1
    }

    /// Copies `byteCount` bytes at `position` into `destination`, and fewer only at the end of the file.
    ///
    /// Returns the number of bytes copied, 0 at the end of the file, or a negative number on an error.
    func read(at position: Int64, into destination: UnsafeMutableRawPointer, byteCount: Int) -> Int {
        state.withLock { state in
            let buffer = state.buffer
            return state.blocks.read(at: position, into: destination, byteCount: byteCount) {
                readFromKotlin(at: $0, into: $1, byteCount: $2, through: buffer)
            }
        }
    }

    /// Reads as `read` does, from the Kotlin reader, which copies at most `buffer`'s size at a time.
    private func readFromKotlin(
        at position: Int64,
        into destination: UnsafeMutableRawPointer,
        byteCount: Int,
        through buffer: DirectBuffer?
    ) -> Int {
        guard let buffer = buffer?.address else {
            return -2
        }

        attachThreadUntilItExits()
        return readInChunks(byteCount: byteCount, readChunk: { copiedByteCount, remainingByteCount in
            let chunkPosition = position.saturatingAdding(Int64(copiedByteCount))
            let requestedByteCount = JavaInt(clamping: remainingByteCount)
            let result = try? call("readAt", arguments: [JavaLong(chunkPosition), requestedByteCount]) as JavaInt
            let bytesRead = min(Int(result ?? -2), remainingByteCount)
            if bytesRead > 0 {
                (destination + copiedByteCount).copyMemory(from: buffer, byteCount: bytesRead)
            }

            return bytesRead
        })
    }

    /// The reader as the demuxer reads it.
    var source: MediaSource {
        MediaSource(size: { self.size }, read: { self.read(at: $0, into: $1, byteCount: $2) })
    }

    deinit {
        attachThreadUntilItExits()
        try? call("close")
    }

    /// Attaches the calling thread to the JVM through SDL, which detaches it as the thread exits.
    ///
    /// The demuxer reads on libdispatch workers, which exit after a while idle, and an attached thread must not exit.
    private func attachThreadUntilItExits() {
        _ = SDL_AndroidGetJNIEnv()
    }
}

/// A media file's bytes, as the demuxer reads them.
///
/// `MediaReader` gives the bytes of a URL. Tests read a local file.
final class MediaSource: Sendable {
    /// The file's size in bytes, or -1 while it is unknown.
    let size: @Sendable () -> Int64

    /// Copies `byteCount` bytes at `position` into `destination`, and fewer only at the end of the file.
    ///
    /// Returns the number of bytes copied, 0 at the end of the file, or a negative number on an error.
    let read: @Sendable (
        _ position: Int64,
        _ destination: UnsafeMutableRawPointer,
        _ byteCount: Int
    ) -> Int

    init(
        size: @escaping @Sendable () -> Int64,
        read: @escaping @Sendable (_ position: Int64, _ destination: UnsafeMutableRawPointer, _ byteCount: Int) -> Int
    ) {
        self.size = size
        self.read = read
    }
}

/// The NDK's demuxer over a `MediaSource`.
///
/// It reads the file's tracks and their samples in file order.
final class MediaExtractor {
    struct Track: Sendable {
        let index: Int
        let mime: String
        let durationMicroseconds: Int64

        var isVideo: Bool { mime.hasPrefix("video/") }
        var isAudio: Bool { mime.hasPrefix("audio/") }
    }

    let extractor: OpaquePointer
    let tracks: [Track]
    private let dataSource: OpaquePointer
    private let source: MediaSource

    init?(source: MediaSource) {
        guard let extractor = AMediaExtractor_new() else {
            return nil
        }

        guard let dataSource = AMediaDataSource_new() else {
            AMediaExtractor_delete(extractor)
            return nil
        }

        AMediaDataSource_setUserdata(dataSource, Unmanaged.passUnretained(source).toOpaque())
        AMediaDataSource_setReadAt(dataSource) { userdata, offset, buffer, size in
            guard let userdata, let buffer else {
                return -1
            }

            let source = Unmanaged<MediaSource>.fromOpaque(userdata).takeUnretainedValue()
            return source.read(Int64(offset), buffer, Int(size))
        }

        AMediaDataSource_setGetSize(dataSource) { userdata in
            guard let userdata else {
                return -1
            }

            return Int(clamping: Unmanaged<MediaSource>.fromOpaque(userdata).takeUnretainedValue().size())
        }

        AMediaDataSource_setClose(dataSource) { _ in }

        guard AMediaExtractor_setDataSourceCustom(extractor, dataSource) == AMEDIA_OK else {
            AMediaExtractor_delete(extractor)
            AMediaDataSource_delete(dataSource)
            return nil
        }

        self.extractor = extractor
        self.dataSource = dataSource
        self.source = source

        let trackCount = Int(AMediaExtractor_getTrackCount(extractor))
        tracks = (0 ..< trackCount).compactMap { index in
            guard let format = AMediaExtractor_getTrackFormat(extractor, Int(index)).map(MediaFormat.init) else {
                return nil
            }

            return format.withFormat { format in
                var mime: UnsafePointer<CChar>?
                _ = AMediaFormat_getString(format, MediaFormatKey.mime, &mime)

                var duration: Int64 = 0
                _ = AMediaFormat_getInt64(format, MediaFormatKey.duration, &duration)

                return Track(index: index, mime: mime.map { String(cString: $0) } ?? "", durationMicroseconds: duration)
            }
        }
    }

    /// The format of `track`, a copy of the extractor's that its holder owns.
    func format(of track: Track) -> MediaFormat? {
        AMediaExtractor_getTrackFormat(extractor, track.index).map(MediaFormat.init)
    }

    deinit {
        AMediaExtractor_delete(extractor)
        AMediaDataSource_delete(dataSource)
    }
}

/// An `AMediaFormat *`, deleted with the last reference.
///
/// It is `@unchecked Sendable` because the format is only reached through `withFormat`, which holds a lock: reading a
/// string from a format writes the string into the format's cache.
final class MediaFormat: @unchecked Sendable {
    private let format: OpaquePointer
    private let lock = Mutex(())

    init(format: OpaquePointer) {
        self.format = format
    }

    func withFormat<Result>(_ body: (OpaquePointer) -> Result) -> Result {
        lock.withLock { _ in body(format) }
    }

    deinit {
        AMediaFormat_delete(format)
    }
}

/// The keys of an `AMediaFormat`.
///
/// The NDK declares its `AMEDIAFORMAT_KEY_*` as mutable globals, which Swift 6 won't read. These are their values, the
/// constants of Java's `MediaFormat`.
enum MediaFormatKey {
    static let mime = "mime"
    static let duration = "durationUs"
    static let width = "width"
    static let height = "height"
    static let channelCount = "channel-count"
    static let sampleRate = "sample-rate"
    static let pcmEncoding = "pcm-encoding"
    static let colorStandard = "color-standard"
    static let colorRange = "color-range"
    static let colorFormat = "color-format"
    static let stride = "stride"
    static let sliceHeight = "slice-height"
    static let crop = "crop"
    static let imageData = "image-data"
}

/// The 32-bit integer `key` of `format` (an `AMediaFormat *`), if it has one.
func mediaFormatInteger(_ format: OpaquePointer, _ key: String) -> Int? {
    var value: Int32 = 0
    return AMediaFormat_getInt32(format, key, &value) ? Int(value) : nil
}
#endif
