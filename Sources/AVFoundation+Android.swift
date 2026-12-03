#if os(Android)
import CAndroidMedia

public struct CMTime: Equatable, Sendable {
    public var value: Int64
    public var timescale: Int32

    public init(value: Int64, timescale: Int32) {
        self.value = value
        self.timescale = timescale
    }

    public init(seconds: Double, preferredTimescale: Int32) {
        let value = (seconds * Double(preferredTimescale)).rounded()
        self.init(value: Int64(saturating: value), timescale: preferredTimescale)
    }

    public static let zero = CMTime(value: 0, timescale: 1)

    public var seconds: Double { timescale == 0 ? .nan : Double(value) / Double(timescale) }

    var microseconds: Int64 {
        if timescale == 0 {
            return 0
        }

        let (scaledValue, overflowed) = value.multipliedReportingOverflow(by: 1_000_000)
        return overflowed ? Int64(saturating: seconds * 1_000_000) : scaledValue / Int64(timescale)
    }

    init(microseconds: Int64) {
        self.init(value: microseconds, timescale: 1_000_000)
    }
}

public struct CMTimeRange: Equatable, Sendable {
    public var start: CMTime
    public var duration: CMTime

    public init(start: CMTime, duration: CMTime) {
        self.start = start
        self.duration = duration
    }

    public var end: CMTime { CMTime(microseconds: start.microseconds.saturatingAdding(duration.microseconds)) }
}

public enum AVMediaType: Sendable {
    case video, audio, text
}

/// A property of an asset that loads asynchronously, as `AVAsset.load(_:)` takes it.
public struct AVAsyncProperty<Root, Value>: Sendable {
    fileprivate let load: @Sendable (AVAsset) async throws -> Value
}

extension AVAsyncProperty where Root == AVAsset, Value == [AVAssetTrack] {
    public static var tracks: AVAsyncProperty<AVAsset, [AVAssetTrack]> {
        AVAsyncProperty { try await $0.loadTracks() }
    }
}

public final class AVAssetTrack: Sendable {
    public let mediaType: AVMediaType
    public let timeRange: CMTimeRange

    init(mediaType: AVMediaType, timeRange: CMTimeRange) {
        self.mediaType = mediaType
        self.timeRange = timeRange
    }
}

public class AVAsset: @unchecked Sendable {
    public func load<Value>(_ property: AVAsyncProperty<AVAsset, Value>) async throws -> Value {
        try await property.load(self)
    }

    func loadTracks() async throws -> [AVAssetTrack] { [] }
}

public enum AVAssetError: Error {
    case unreadable(url: String)
}

/// A media file at a URL (http, https or a file path), read through the shared disk cache.
public final class AVURLAsset: AVAsset, @unchecked Sendable {
    public let url: URL

    @MainActor
    public init(url: URL) {
        self.url = url
    }

    @MainActor
    func makeReader() -> MediaReader? {
        try? MediaReader(url: url)
    }

    override func loadTracks() async throws -> [AVAssetTrack] {
        guard let reader = await makeReader() else {
            throw AVAssetError.unreadable(url: url)
        }

        return try await Task.detached {
            guard let extractor = MediaExtractor(source: reader.source) else {
                throw AVAssetError.unreadable(url: reader.url)
            }

            return extractor.tracks.map { track in
                let duration = CMTime(microseconds: track.durationMicroseconds)
                return AVAssetTrack(
                    mediaType: AVURLAsset.mediaType(of: track),
                    timeRange: CMTimeRange(start: .zero, duration: duration)
                )
            }
        }.value
    }

    private static func mediaType(of track: MediaExtractor.Track) -> AVMediaType {
        if track.isVideo {
            return .video
        }

        return track.isAudio ? .audio : .text
    }
}

public enum AVAudioTimePitchAlgorithm: Sendable {
    case spectral, timeDomain, varispeed
}

@MainActor
public final class AVPlayerItem {
    public let asset: AVAsset
    /// Accepted for compatibility. A changed rate always keeps the pitch through time-domain stretching.
    public var audioTimePitchAlgorithm: AVAudioTimePitchAlgorithm = .timeDomain

    /// The video's size, once a player has read it from the file. Zero until then.
    public internal(set) var presentationSize: CGSize = .zero {
        didSet {
            if presentationSize == oldValue {
                return
            }

            for observer in presentationSizeObservers.values {
                observer()
            }
        }
    }

    private var presentationSizeObservers: [Int: () -> Void] = [:]
    private var lastObserverIdentifier = 0

    public init(asset: AVAsset) {
        self.asset = asset
    }

    /// Calls `changeHandler` whenever `presentationSize` changes.
    ///
    /// `presentationSize` is the only property that can be observed.
    public func observe<Value>(
        _ keyPath: KeyPath<AVPlayerItem, Value>,
        changeHandler: @escaping (AVPlayerItem, NSKeyValueObservedChange<Value>) -> Void
    ) -> NSKeyValueObservation {
        precondition(keyPath == \AVPlayerItem.presentationSize, "Only presentationSize can be observed")

        lastObserverIdentifier += 1
        let identifier = lastObserverIdentifier
        presentationSizeObservers[identifier] = { [unowned self] in changeHandler(self, NSKeyValueObservedChange()) }

        return NSKeyValueObservation { [weak self] in
            MainActor.assumeIsolated {
                _ = self?.presentationSizeObservers.removeValue(forKey: identifier)
            }
        }
    }
}

/// An observation made by `observe(_:changeHandler:)`.
///
/// It ends with `invalidate()` or when it is released.
public final class NSKeyValueObservation {
    private var onInvalidate: (() -> Void)?

    init(onInvalidate: @escaping () -> Void) {
        self.onInvalidate = onInvalidate
    }

    var isValid: Bool { onInvalidate != nil }

    public func invalidate() {
        onInvalidate?()
        onInvalidate = nil
    }

    deinit { invalidate() }
}

public struct NSKeyValueObservedChange<Value> {}
#endif
