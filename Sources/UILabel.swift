public enum NSTextAlignment: Int, Sendable {
    case center
    case left
    case right

    internal func contentsGravity() -> CALayerContentsGravity {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

public enum NSLineBreakMode: Int, Sendable {
    case byTruncatingTail
}

@MainActor
open class UILabel: UIView {
    open var numberOfLines: Int = 1 {
        didSet { if numberOfLines != oldValue { setNeedsDisplay() } }
    }
    
    open var text: String? {
        didSet { if text != oldValue { setNeedsDisplay() } }
    }

    /// Multi-font inline text (e.g. a bold label + regular value). When set, takes precedence
    /// over `text`/`font` for both sizing and drawing. Only the `.font` attribute is honoured.
    open var attributedText: NSAttributedString? {
        didSet { setNeedsDisplay() }
    }

    open var textColor: UIColor = .black {
        didSet { if textColor != oldValue { setNeedsDisplay() } }
    }

    open var textAlignment: NSTextAlignment = .left {
        didSet { updateLayerContentsGravityFromTextAlignment() }
    }

    open var lineBreakMode: NSLineBreakMode = .byTruncatingTail {
        didSet { if lineBreakMode != oldValue { setNeedsDisplay() } }
    }

    open var adjustsFontSizeToFitWidth = false {
        didSet {
            if adjustsFontSizeToFitWidth != oldValue {
                setNeedsDisplay()
            }
        }
    }

    open var minimumScaleFactor: CGFloat = 0 {
        didSet {
            if minimumScaleFactor != oldValue {
                setNeedsDisplay()
            }
        }
    }

    private func updateLayerContentsGravityFromTextAlignment() {
        layer.contentsGravity = textAlignment.contentsGravity()
    }

    private static let defaultFont: UIFont = .systemFont(ofSize: 16)

    open var font: UIFont! = defaultFont {
        didSet {
            if font == nil { font = Self.defaultFont }
            if font != oldValue { setNeedsDisplay() }
        }
    }

    override open var frame: CGRect {
        didSet { if oldValue.size != frame.size { setNeedsDisplay() } }
    }

    override open var bounds: CGRect {
        didSet {
            if oldValue.size != bounds.size {
                setNeedsDisplay()
            }
        }
    }

    // Available width in device pixels, rounded up to a whole pixel. A label sized to exactly
    // fit stores its width as `textPixels / scale`; multiplying back by scale can land a hair
    // below `textPixels` at fractional scales, so rounding up recovers the whole pixel and text
    // that fits isn't clipped.
    private func wrapLengthInPixels(width: CGFloat) -> Int {
        Int(clamping: min((width * UIScreen.main.scale).rounded(.up), CGFloat(Int32.max)))
    }

    /// Wrap width in device pixels for the attributed-text path (0 = single line = no wrapping).
    private var attributedWrapLength: Int {
        numberOfLines != 1 ? wrapLengthInPixels(width: bounds.width) : 0
    }

    private func wrappedLines(width: CGFloat) -> [String]? {
        guard numberOfLines != 1, let text = text, width > 0, let renderer = font.fontRenderer else { return nil }
        return renderer.wordWrappedLines(of: text, wrapLength: wrapLengthInPixels(width: width), maximumLineCount: numberOfLines, truncatesTail: lineBreakMode == .byTruncatingTail)
    }

    func font(fitting text: String) -> UIFont {
        guard adjustsFontSizeToFitWidth, minimumScaleFactor > 0, bounds.width > 0 else {
            return font
        }

        let textWidth = text.size(with: font).width
        guard textWidth > bounds.width else {
            return font
        }

        let onePixel = 1 / UIScreen.main.scale
        let pointSize = font.pointSize
        let minimumPointSize = max(pointSize * minimumScaleFactor, onePixel)
        var fittedPointSize = max(minimumPointSize, pointSize * bounds.width / textWidth)
        var fittedFont = UIFont(descriptor: font.fontDescriptor, size: fittedPointSize)

        // Glyph advances round up to whole pixels, so text scaled to the width can still be several pixels too wide.
        while text.size(with: fittedFont).width > bounds.width, fittedPointSize - onePixel >= minimumPointSize {
            fittedPointSize -= onePixel
            fittedFont = UIFont(descriptor: font.fontDescriptor, size: fittedPointSize)
        }

        return fittedFont
    }

    open override func draw() {
        super.draw()
        if let attributedText = attributedText {
            layer.contents = FontRenderer.renderAttributedString(attributedText, color: textColor, wrapLength: attributedWrapLength, alignment: textAlignment, defaultFont: font)
            return
        }
        guard let text, let renderer = font.fontRenderer else {
            layer.contents = nil
            return
        }
        if let lines = wrappedLines(width: bounds.width) {
            layer.contents = renderer.render(lines: lines, color: textColor, wrapLength: wrapLengthInPixels(width: bounds.width), alignment: textAlignment)
            return
        }
        // Single-line, tail-truncating labels get a trailing ellipsis to fit their width, matching
        // UIKit's default behaviour instead of overflowing/clipping.
        let truncates = numberOfLines == 1 && lineBreakMode == .byTruncatingTail && bounds.width > 0
        let singleLineRenderer = font(fitting: text).fontRenderer ?? renderer
        layer.contents = singleLineRenderer.render(truncates ? singleLineRenderer.truncateTextIfNeeded(text, wrapLength: CGFloat(wrapLengthInPixels(width: bounds.width))) : text, color: textColor)
    }

    override open func display(_ layer: CALayer) {
        self.draw()
    }

    override public init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        updateLayerContentsGravityFromTextAlignment()
    }

    override open var intrinsicContentSize: CGSize {
        sizeThatFits(bounds.size)
    }

    override open func sizeThatFits(_ size: CGSize) -> CGSize {
        if let attributedText = attributedText {
            let sizeInPixels = FontRenderer.getAttributedStringSize(
                attributedText,
                wrapLength: attributedWrapLength,
                defaultFont: font
            )

            return sizeInPixels / UIScreen.main.scale
        }
        if let lines = wrappedLines(width: size.width > 0 ? size.width : bounds.width), let renderer = font.fontRenderer {
            return renderer.size(ofLines: lines) / UIScreen.main.scale
        }

        guard let text = self.text else { return .zero }
        return text.size(with: self.font)
    }

    open var shadowColor: UIColor? {
        get { return layer.shadowColor }
        set { layer.shadowColor = newValue?.cgColor }
    }
}
