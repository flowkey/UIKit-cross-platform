@MainActor
open class UIFont {
    public let fontName: String
    public var familyName: String? {
        return renderer?.getFontFamilyName()
    }
    public var pointSize: CGFloat
    public var lineHeight: CGFloat {
        return CGFloat(renderer?.getLineHeight() ?? 0) / UIScreen.main.scale
    }
    public var ascender: CGFloat {
        CGFloat(renderer?.getAscent() ?? 0) / UIScreen.main.scale
    }
    public var descender: CGFloat {
        CGFloat(renderer?.getDescent() ?? 0) / UIScreen.main.scale
    }
    public var capHeight: CGFloat {
        CGFloat(renderer?.getCapHeight() ?? 0) / UIScreen.main.scale
    }

    /**
        Change this value after loading the desired system font via `UIFont.loadFont(fromPath: String)`.
        Note: The name you provide here is `.fontName` of the loaded `UIFont` instance. We can't set a
        `UIFont` as the value here, because each `UIFont` is associated with a size. `CGFont` would be a
        better level of abstraction for that reason, but we haven't implemented it (yet?)
     */
    public internal(set) static var systemFontFamilyName = "Roboto"

    public static func boldSystemFont(ofSize size: CGFloat) -> UIFont {
        return systemFont(ofSize: size, weight: Weight.bold)
    }

    public static func systemFont(ofSize size: CGFloat, weight: Weight = .regular) -> UIFont {
        return UIFont(name: systemFontFamilyName + "-" + weight.toString(), size: size)!
    }

    public init?(name: String, size: CGFloat) {
        let name = name.lowercased()
        let size = Int32(clamping: size * UIScreen.main.scale)

        self.fontName = name
        self.pointSize = CGFloat(size)
        self.cascadeList = []
    }

    public init(descriptor: UIFontDescriptor, size: CGFloat) {
        let size = size > 0 ? size : descriptor.pointSize
        self.fontName = (descriptor.fontName ?? UIFont.systemFontFamilyName).lowercased()
        self.pointSize = CGFloat(Int32(clamping: size * UIScreen.main.scale))
        self.cascadeList = descriptor.cascadeList
    }

    public var fontDescriptor: UIFontDescriptor {
        UIFontDescriptor(fontAttributes: [
            .name: fontName,
            .size: pointSize / UIScreen.main.scale,
            .cascadeList: cascadeList,
        ])
    }

    /// The fonts this font's missing glyphs are taken from, before `UIFont.systemCascadeList`.
    private let cascadeList: [UIFontDescriptor]

    #if os(Android)
    private static let systemCascadeFontPaths = [
        "/system/fonts/NotoSansSymbols-Regular-Subsetted.ttf",
        "/system/fonts/NotoSansSymbols-Regular-Subsetted2.ttf",
        "/system/fonts/Roboto-Regular.ttf",
        "/system/fonts/DroidSans.ttf",
    ]
    #endif

    /// The system fonts every font takes missing glyphs from, after its own cascade list. Each is
    /// registered under its path, as some share a family and style name with fonts the app bundles.
    private static var systemCascadeList: [UIFontDescriptor] {
        #if os(Android)
        return systemCascadeFontPaths.compactMap { path in
            let name = path.lowercased()
            if cachedFontFiles[name] == nil {
                guard let dataProvider = CGDataProvider(filepath: path) else { return nil }
                cachedFontFiles[name] = dataProvider
            }
            return UIFontDescriptor(fontAttributes: [.name: name])
        }
        #else
        return []
        #endif
    }

    // MARK: Implementation details:

    /// Renderer is the interface to our rendering backend (at time of writing, SDL_ttf)
    /// If we ever want to change the backend, we should only have to change the FontRenderer class:
    fileprivate var renderer: FontRenderer? {
        // We access the renderer from the cache every time because it may have been replaced since this UIFont was inited
        guard let fontData = UIFont.cachedFontFiles[fontName] else {
            print("Tried to load \(fontName) but it wasn't in UIFont.__availableFonts: \(UIFont.cachedFontFiles)")
            return nil
        }

        let cascadeFontNames = (cascadeList + UIFont.systemCascadeList).compactMap { $0.fontName?.lowercased() }
        let cacheKey = ([fontName] + cascadeFontNames).joined(separator: ",") + String(describing: pointSize)

        if let renderer = FontRenderer.cache[cacheKey] {
            return renderer
        }

        let cascadeFontData = cascadeFontNames.compactMap { UIFont.cachedFontFiles[$0] }
        guard let newlyLoadedRenderer = FontRenderer(fontData, size: Int32(pointSize), cascade: cascadeFontData) else {
            return nil
        }

        FontRenderer.cache[cacheKey] = newlyLoadedRenderer
        return newlyLoadedRenderer
    }

    /// The rendering backend for this font, exposed for multi-font (styled-run) rendering.
    internal var fontRenderer: FontRenderer? { renderer }
}

// MARK: Caches
extension UIFont {
    /// We store the TTF files we load into memory so we can quickly make more `FontRenderer` instances.
    private static var cachedFontFiles: [String: CGDataProvider] = [:]

    /// We call this when deinitialising the UIApplication to recover the memory they used
    static func clearCachedFontFiles() {
        cachedFontFiles.removeAll()
    }

    /// A list of Fonts loaded by and available to UIKit Cross Platform.
    /// Note: this API is subject to change.
    static public var __availableFonts: [String] {
        return Array(cachedFontFiles.keys)
    }
}

extension UIFont: Equatable {
    public static func == (lhs: UIFont, rhs: UIFont) -> Bool {
        return lhs.fontName == rhs.fontName && lhs.pointSize == rhs.pointSize
    }
}

extension UIFont {
    public struct Weight: RawRepresentable {
        public typealias RawValue = CGFloat
        public let rawValue: CGFloat

        public init?(rawValue: CGFloat) {
            self.rawValue = rawValue
        }

        public static let thin = Weight(rawValue: -0.6)!
        public static let light = Weight(rawValue: -0.4)!
        public static let regular = Weight(rawValue: 0.0)!
        public static let medium = Weight(rawValue: 0.23)!
        public static let semibold = Weight(rawValue: 0.3)!
        public static let bold = Weight(rawValue: 0.4)!
        public static let black = Weight(rawValue: 0.62)!

        public func toString() -> String {
            switch self.rawValue {
            case -1 ..< -0.5: return "thin"
            case -0.5 ..< -0.2: return "light"
            case -0.2 ..< 0.1: return "regular"
            case 0.1 ..< 0.3: return "medium"
            case 0.3 ..< 0.5: return "bold"
            case 0.5 ..< 1.0: return "black"
            default: preconditionFailure("Invalid font weight. Value must be between -1 and 1")
            }
        }
    }
}

@MainActor
extension UIFont {
    public enum LoadingError: Error {
        case couldNotOpenDataFile, couldNotDecodeFont
    }

    internal static func loadSystemFonts() {
        Bundle(for: UIFont.self).paths(forResourcesOfType: "ttf", inDirectory: nil).forEach { path in
            (try? setSystemFont(fromPath: path)) ?? print("Couldn't load font from \(path)")
        }
    }

    @discardableResult
    public static func loadFont(fromPath path: String) throws -> FontRenderer {
        guard let dataProvider = CGDataProvider(filepath: path) else {
            throw LoadingError.couldNotOpenDataFile
        }

        guard let fontRenderer = FontRenderer(dataProvider, size: 0) else {
            throw LoadingError.couldNotDecodeFont
        }

        let fontFamilyName = fontRenderer.getFontFamilyName() ?? "unknown"
        let fontStyleName = fontRenderer.getFontStyleName() ?? "unknown"
        let fontName = "\(fontFamilyName)-\(fontStyleName)".lowercased()

        UIFont.cachedFontFiles[fontName] = dataProvider

        return fontRenderer
    }

    public static func setSystemFont(fromPath path: String) throws {
        systemFontFamilyName = try loadFont(fromPath: path).getFontFamilyName()!
    }
}

extension String {
    @MainActor
    public func size(with font: UIFont) -> CGSize {
        guard let renderer = font.renderer else {
            return .zero
        }

        return renderer.singleLineSize(of: self) / UIScreen.main.scale
    }
}
