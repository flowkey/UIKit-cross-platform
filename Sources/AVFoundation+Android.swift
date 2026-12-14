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

/// The class is `@unchecked Sendable` because it has no stored properties, and its subclass `AVURLAsset` only `let`s of
/// `Sendable` types. It can't be checked, as a class that isn't final can't be.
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
    /// `keyPath` is there to match AVFoundation's signature. `presentationSize` is the only property it observes.
    /// A key path to any other `CGSize` property, such as one an extension adds, gives an observation that never
    /// reports.
    public func observe(
        _ keyPath: KeyPath<AVPlayerItem, CGSize>,
        changeHandler: @escaping (AVPlayerItem, NSKeyValueObservedChange<CGSize>) -> Void
    ) -> NSKeyValueObservation {
        if keyPath != \AVPlayerItem.presentationSize {
            return NSKeyValueObservation(onInvalidate: {})
        }

        lastObserverIdentifier &+= 1
        let identifier = lastObserverIdentifier

        // An observation may be released off the main thread, so its entry goes on the next main turn.
        let observation = NSKeyValueObservation(onInvalidate: { [weak self] in
            guard let self else {
                return
            }

            Task { @MainActor in _ = self.presentationSizeObservers.removeValue(forKey: identifier) }
        })

        presentationSizeObservers[identifier] = { [unowned self, weak observation] in
            if observation?.isValid == true {
                changeHandler(self, NSKeyValueObservedChange())
            }
        }

        return observation
    }
}
#endif
