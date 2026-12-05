#if os(Android)
internal import SDL
import CAndroidMedia
import JNI

/// A media file's bytes, from `org.uikit.MediaReader`.
///
/// `MediaReader` is the disk cache in front of the network.
/// It is made on the main thread and read from one thread at a time.
final class MediaReader: JNIObject, @unchecked Sendable {
    override static var className: String { "org.uikit.MediaReader" }

    private(set) var url = ""
    private var buffer: UnsafeMutableRawPointer?
    /// 16 MB of the file, read 64 KB at a time. The Kotlin reader keeps none.
    private var blocks = ReadBlocks(blockSize: 64 * 1024, maximumBlockCount: 256)

    @MainActor
    convenience init(url: String) throws {
        try self.init(arguments: JavaSDLView(getSDLView()), url)
        self.url = url

        let bufferObject = try jni.call("getBuffer", on: instance, returningObjectType: "java/nio/ByteBuffer")
        buffer = jni.GetDirectBufferAddress(buffer: bufferObject)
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
        blocks.read(at: position, into: destination, byteCount: byteCount, readBlock: readFromKotlin)
    }

    /// Reads as `read` does, from the Kotlin reader, which copies at most its buffer's size at a time.
    private func readFromKotlin(at position: Int64, into destination: UnsafeMutableRawPointer, byteCount: Int) -> Int {
        guard let buffer else {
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
final class MediaExtractor: @unchecked Sendable {
    struct Track {
        let index: Int
        let format: OpaquePointer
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
            guard let format = AMediaExtractor_getTrackFormat(extractor, Int(index)) else {
                return nil
            }

            var mime: UnsafePointer<CChar>?
            _ = AMediaFormat_getString(format, AMEDIAFORMAT_KEY_MIME, &mime)

            var duration: Int64 = 0
            _ = AMediaFormat_getInt64(format, AMEDIAFORMAT_KEY_DURATION, &duration)

            return Track(
                index: index,
                format: format,
                mime: mime.map { String(cString: $0) } ?? "",
                durationMicroseconds: duration
            )
        }
    }

    deinit {
        for track in tracks {
            AMediaFormat_delete(track.format)
        }

        AMediaExtractor_delete(extractor)
        AMediaDataSource_delete(dataSource)
    }
}

/// The 32-bit integer `key` of `format` (an `AMediaFormat *`), if it has one.
func mediaFormatInteger(_ format: OpaquePointer, _ key: UnsafePointer<CChar>) -> Int? {
    var value: Int32 = 0
    return AMediaFormat_getInt32(format, key, &value) ? Int(value) : nil
}
#endif
