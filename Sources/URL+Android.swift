#if os(Android)
public typealias URL = String

extension String {
    public init(fileURLWithPath path: String) { self = path }

    /// The last part of the path, as `URL.lastPathComponent`.
    public var lastPathComponent: String {
        split(separator: "/").last.map(String.init) ?? self
    }

    /// The path without the last component's extension, as `URL.deletingPathExtension()`.
    public func deletingPathExtension() -> String {
        guard let dot = lastIndex(of: "."), !self[dot...].contains("/") else { return self }
        return String(self[..<dot])
    }
}

extension Array where Element == UInt8 {
    /// The file's bytes, as Foundation's `Data(contentsOf:)`: a relative path names one of the app's assets.
    public init(contentsOf url: URL) throws {
        guard let data = Data._fromPathCrossPlatform(url) else { throw DataReadingError.noSuchFile(url) }
        self = data
    }
}

public enum DataReadingError: Error {
    case noSuchFile(String)
}
#endif
