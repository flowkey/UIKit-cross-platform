//
//  UIFontDescriptor.swift
//  UIKit
//

// Like Apple's, it is immutable but holds its attributes as `Any`, which can't be checked for `Sendable`.
open class UIFontDescriptor: @unchecked Sendable {
    public struct AttributeName: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let name = AttributeName(rawValue: "NSFontNameAttribute")
        public static let size = AttributeName(rawValue: "NSFontSizeAttribute")
        /// Fonts that glyphs missing from this font are taken from, in order.
        public static let cascadeList = AttributeName(rawValue: "NSCTFontCascadeListAttribute")
    }

    public let fontAttributes: [AttributeName: Any]

    public init(fontAttributes: [AttributeName: Any] = [:]) {
        self.fontAttributes = fontAttributes
    }

    public convenience init(name fontName: String, size: CGFloat) {
        self.init(fontAttributes: [.name: fontName, .size: size])
    }

    public var pointSize: CGFloat { fontAttributes[.size] as? CGFloat ?? 0 }

    public func addingAttributes(_ attributes: [AttributeName: Any]) -> UIFontDescriptor {
        UIFontDescriptor(fontAttributes: fontAttributes.merging(attributes) { $1 })
    }

    var fontName: String? { fontAttributes[.name] as? String }
    var cascadeList: [UIFontDescriptor] { fontAttributes[.cascadeList] as? [UIFontDescriptor] ?? [] }
}
