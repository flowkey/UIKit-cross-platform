#if os(Android)
public typealias URL = String

extension String {
    public init(fileURLWithPath path: String) {
        self = path
    }

    /// The last part of the path, as `URL.lastPathComponent`.
    public var lastPathComponent: String {
        split(separator: "/").last.map(String.init) ?? self
    }

    /// The path without the last component's extension, as `URL.deletingPathExtension()`.
    public func deletingPathExtension() -> String {
        pathWithoutExtension
    }
}

extension Array where Element == UInt8 {
    /// The file's bytes, as Foundation's `Data(contentsOf:)` reads them.
    ///
    /// A relative path names one of the app's assets.
    public init(contentsOf url: URL) throws(DataReadingError) {
        guard let bytes = Data._fromPathCrossPlatform(url) else {
            throw DataReadingError.unreadableFile(url)
        }

        self = bytes
    }
}

/// The error `Data(contentsOf:)` throws for a file that is missing, has no size or reads short.
public enum DataReadingError: Error, Equatable {
    case unreadableFile(URL)
}
#endif
