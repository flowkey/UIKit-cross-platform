#if os(Android)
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

    @MainActor
    convenience init(url: String) throws {
        try self.init(arguments: JavaSDLView(getSDLView()), url)
        self.url = url

        let bufferObject = try jni.call("getBuffer", on: instance, returningObjectType: "java/nio/ByteBuffer")
        buffer = jni.GetDirectBufferAddress(buffer: bufferObject)
    }

    /// The file's size in bytes, or -1 while it is unknown.
    var size: Int64 { (try? call("getSize") as JavaLong) ?? -1 }

    /// Copies up to `byteCount` bytes at `position` into `destination`.
    ///
    /// Returns the number of bytes copied, 0 at the end of the file, or a negative number on an error.
    func read(at position: Int64, into destination: UnsafeMutableRawPointer, byteCount: Int) -> Int {
        guard let buffer else {
            return -2
        }

        let requestedByteCount = JavaInt(clamping: byteCount)
        let result = try? call("readAt", arguments: [JavaLong(position), requestedByteCount]) as JavaInt
        let bytesRead = Int(result ?? -2)
        if bytesRead > 0 {
            destination.copyMemory(from: buffer, byteCount: bytesRead)
        }

        return bytesRead
    }

    deinit {
        try? call("close")
    }
}

/// The NDK's demuxer over a `MediaReader`.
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
    private let reader: MediaReader

    init?(reader: MediaReader) {
        guard let extractor = AMediaExtractor_new() else {
            return nil
        }

        guard let dataSource = AMediaDataSource_new() else {
            AMediaExtractor_delete(extractor)
            return nil
        }

        AMediaDataSource_setUserdata(dataSource, Unmanaged.passUnretained(reader).toOpaque())
        AMediaDataSource_setReadAt(dataSource) { userdata, offset, buffer, size in
            guard let userdata, let buffer else {
                return -1
            }

            let reader = Unmanaged<MediaReader>.fromOpaque(userdata).takeUnretainedValue()
            return reader.read(at: Int64(offset), into: buffer, byteCount: Int(size))
        }

        AMediaDataSource_setGetSize(dataSource) { userdata in
            guard let userdata else {
                return -1
            }

            return Int(Unmanaged<MediaReader>.fromOpaque(userdata).takeUnretainedValue().size)
        }

        AMediaDataSource_setClose(dataSource) { _ in }

        guard AMediaExtractor_setDataSourceCustom(extractor, dataSource) == AMEDIA_OK else {
            AMediaExtractor_delete(extractor)
            AMediaDataSource_delete(dataSource)
            return nil
        }

        self.extractor = extractor
        self.dataSource = dataSource
        self.reader = reader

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
