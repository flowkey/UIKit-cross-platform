//
//  UILabel.swift
//  UIKit
//
//  Created by Chris on 19.06.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

public enum NSTextAlignment: Int {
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

public enum NSLineBreakMode: Int {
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

    private func updateLayerContentsGravityFromTextAlignment() {
        layer.contentsGravity = textAlignment.contentsGravity()
    }

    open var font: UIFont! = .systemFont(ofSize: 16) {
        didSet {
            if font == nil { font = .systemFont(ofSize: 16) }
            if font != oldValue { setNeedsDisplay() }
        }
    }

    override open var frame: CGRect {
        didSet { if oldValue.size != frame.size { setNeedsDisplay() } }
    }

    /// Wrap width in device pixels for the attributed-text path (0 = single line = no wrapping).
    private var attributedWrapLength: Int {
        Int((numberOfLines != 1 ? bounds.width : 0) * (UIScreen.lastKnownScreenScale ?? 2))
    }

    // Available width in device pixels, rounded up to a whole pixel. A label sized to exactly
    // fit stores its width as `textPixels / scale`; multiplying back by scale can land a hair
    // below `textPixels` at fractional scales, so rounding up recovers the whole pixel and text
    // that fits isn't clipped.
    private func wrapLengthInPixels(width: CGFloat) -> CGFloat {
        (width * (UIScreen.lastKnownScreenScale ?? 2)).rounded(.up)
    }

    private func wrappedLines(width: CGFloat) -> (lines: [String], wrapLength: Int, renderer: FontRenderer)? {
        guard numberOfLines != 1, let text = text, width > 0, let renderer = font.fontRenderer else { return nil }
        let wrapLength = Int(min(wrapLengthInPixels(width: width), CGFloat(Int32.max)))
        let lines = renderer.wordWrappedLines(of: text, wrapLength: wrapLength, maximumLineCount: numberOfLines, truncatesTail: lineBreakMode == .byTruncatingTail)
        return (lines, wrapLength, renderer)
    }

    open override func draw() {
        super.draw()
        if let attributedText = attributedText {
            layer.contents = FontRenderer.renderAttributedString(attributedText, color: textColor, wrapLength: attributedWrapLength, alignment: textAlignment, defaultFont: font)
            return
        }
        if let wrapped = wrappedLines(width: bounds.width) {
            layer.contents = wrapped.renderer.render(lines: wrapped.lines, color: textColor, wrapLength: wrapped.wrapLength, alignment: textAlignment)
            return
        }
        // Single-line, tail-truncating labels get a trailing ellipsis to fit their width, matching
        // UIKit's default behaviour instead of overflowing/clipping.
        var textToRender = text
        if numberOfLines == 1, lineBreakMode == .byTruncatingTail, let text = text, bounds.width > 0, let renderer = font.fontRenderer {
            textToRender = renderer.truncateTextIfNeeded(text, wrapLength: wrapLengthInPixels(width: bounds.width))
        }

        layer.contents = font.render(textToRender, color: textColor)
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
            return FontRenderer.getAttributedStringSize(attributedText, wrapLength: attributedWrapLength, defaultFont: font) / (UIScreen.lastKnownScreenScale ?? 2)
        }
        if let wrapped = wrappedLines(width: size.width > 0 ? size.width : bounds.width) {
            return wrapped.renderer.size(ofLines: wrapped.lines) / (UIScreen.lastKnownScreenScale ?? 2)
        }

        guard let text = self.text else { return .zero }
        return text.size(with: self.font)
    }

    open var shadowColor: UIColor? {
        get { return layer.shadowColor }
        set { layer.shadowColor = newValue?.cgColor }
    }
}
