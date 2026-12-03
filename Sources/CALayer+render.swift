//
//  CALayer+render.swift
//  UIKit
//
//  Created by Chris on 27.06.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

extension CALayer {
    @MainActor
    final func render(with renderer: GPURenderer, parentAbsoluteOpacity: Float = 1) {
        var opacity = self.opacity * parentAbsoluteOpacity
        if isHidden || opacity < 0.01 { return }

        // The basis for all our transformations is `position` (in parent coordinates), which in this layer's
        // coordinates is `anchorPoint`. To make this happen, we translate (in our parent's coordinate system
        // – which may in turn be affected by its parents, and so on) to `position`, and then render rectangles
        // which may (and often do) start at a negative `origin` based on our (bounds) `size` and `anchorPoint`:
        let parentOriginTransform = renderer.transform
        let translationToPosition = CATransform3DMakeTranslation(position.x, position.y, zPosition)
        let modelViewTransform = parentOriginTransform * translationToPosition * self.transform

        // Now that we're in our own coordinate system based around `anchorPoint` (which is generally the middle of
        // bounds.size), we need to find the top left of the rectangle in order to be able to render rectangles.
        // Since we have already applied our own `transform`, we can work in our own (`bounds.size`) units.
        let deltaFromAnchorPointToOrigin = CGPoint(
            x: -(bounds.width * anchorPoint.x),
            y: -(bounds.height * anchorPoint.y)
        )
        let renderedBoundsRelativeToAnchorPoint = CGRect(origin: deltaFromAnchorPointToOrigin, size: bounds.size)

        // Don't render anything that's entirely offscreen:
        let absoluteFrame = renderedBoundsRelativeToAnchorPoint.applying(modelViewTransform)
        guard absoluteFrame.intersects(UIScreen.main.bounds) else { return }

        self.hasBeenRenderedInThisPartOfOverallLayerHierarchy = true
        renderer.transform = modelViewTransform

        // MARK: Masking / clipping rect

        let previousClippingRect = renderer.clippingRect

        if masksToBounds {
            // If a previous clippingRect exists restrict it further, otherwise just set it:
            renderer.clippingRect = previousClippingRect?.intersection(absoluteFrame) ?? absoluteFrame
        }

        // As in Core Animation, group opacity, rounded-corner clipping and masks apply to the sublayers too, which is drawn
        // offscreen and composited once.
        let hasSublayers = sublayers?.isEmpty == false
        let groupOpacity = opacity
        let rendersAsGroup = allowsGroupOpacity && self.opacity < 1 && hasSublayers
        let clipsToCorners = masksToBounds && cornerRadius > 0 && (hasSublayers || contents != nil)
        let rendersOffscreen = (rendersAsGroup || clipsToCorners || (mask != nil && hasSublayers)) && renderer.beginOffscreenGroup()
        if rendersOffscreen, rendersAsGroup { opacity = 1 }
        var groupMask: (image: CGImage, frame: CGRect)?

        // If a mask exists, take it into account when rendering by combining absoluteFrame with the mask's frame
        if let mask = mask {
            // The mask's frame is in this layer's own (bounds) coordinate space, so it must go through the
            // same transform as the layer's content to become an absolute clip rect.
            let maskFrame = (mask._presentation ?? mask).frame
            let maskAbsoluteFrame = maskFrame.offsetBy(deltaFromAnchorPointToOrigin).applying(modelViewTransform)

            // Don't intersect with previousClippingRect: in a case where both `masksToBounds` and `mask` are
            // present, using previousClippingRect would not constrain the area as much as it might otherwise
            renderer.clippingRect = renderer.clippingRect?.intersection(maskAbsoluteFrame) ?? maskAbsoluteFrame

            // The mask isn't in the sublayer tree, so render it here to populate its `contents`. Only the
            // mask's `contents` are honoured (it's `display()`d, not rendered) — a mask relying on its own
            // backgroundColor/border/sublayers is NOT applied. Fine for image/CAGradientLayer masks.
            if mask.contentsScale != contentsScale { mask.contentsScale = contentsScale }
            if mask.needsDisplay() { mask.display(); mask._needsDisplay = false }

            if let maskContents = mask.contents {
                let layerMask = (image: maskContents, frame: maskFrame.offsetBy(deltaFromAnchorPointToOrigin))
                if rendersOffscreen { groupMask = layerMask } else { renderer.mask = layerMask }
            }
        }

        // Core Animation draws a layer's shadow automatically: a feathered fill *behind* the layer's own background,
        // honouring shadowColor / Offset / Radius / Opacity and shadowPath. The shadow follows `shadowPath` if set (its own
        // rect and corner radius, given in the layer's coordinate space), otherwise the layer's rounded bounds.
        let shadowAlpha = shadowColor == nil ? 0 : shadowOpacity * opacity
        if let shadowColor, shadowAlpha > 0.01 {
            let shadowShape = shadowPath?.boundingBox.offsetBy(deltaFromAnchorPointToOrigin) ?? renderedBoundsRelativeToAnchorPoint
            renderer.shadow(
                shadowShape.offsetBy(CGPoint(x: shadowOffset.width, y: shadowOffset.height)),
                colour: shadowColor.withAlphaComponent(CGFloat(shadowAlpha)),
                cornerRadius: shadowPath?.cornerRadius ?? cornerRadius,
                maskedCorners: shadowPath == nil ? maskedCorners : .all,
                blurRadius: shadowRadius
            )
        }

        if let backgroundColor = backgroundColor {
            let backgroundColorOpacity = opacity * backgroundColor.alphaValue.toNormalisedFloat()
            renderer.fill(
                renderedBoundsRelativeToAnchorPoint,
                with: backgroundColor.withAlphaComponent(CGFloat(backgroundColorOpacity)),
                cornerRadius: cornerRadius,
                maskedCorners: maskedCorners
            )
        }

        if borderWidth > 0 {
            renderer.outline(
                renderedBoundsRelativeToAnchorPoint,
                lineColour: borderColor.multiplyingAlpha(by: opacity),
                lineThickness: borderWidth,
                cornerRadius: cornerRadius,
                maskedCorners: maskedCorners
            )
        }

        if needsDisplay() {
            display()
            _needsDisplay = false
        }

        if let contents = contents {
            if contentsCenter != .defaultContentsCenter, contentsGravity == .resize {
                renderNineSlice(contents, in: renderedBoundsRelativeToAnchorPoint, opacity: opacity, renderer: renderer)
            } else {
                let gravity = ContentsGravityTransformation(for: self)
                let size = CGSize(
                    width: CGFloat(contents.width) * gravity.scale.width / contentsScale,
                    height: CGFloat(contents.height) * gravity.scale.height / contentsScale)
                // The contents' anchor point sits at the gravity's offset from this layer's anchor point.
                let origin = CGPoint(x: gravity.offset.x - size.width * anchorPoint.x, y: gravity.offset.y - size.height * anchorPoint.y)
                renderer.blit(contents, in: CGRect(origin: origin, size: size), opacity: opacity)
            }
        }

        renderContent(at: deltaFromAnchorPointToOrigin - bounds.origin, opacity: opacity, renderer: renderer)

        renderer.mask = nil

        if let sublayers = sublayers {
            // `position` is always relative from the parent's origin, but the transform is currently focused on `self.position`
            // rather than the `origin` we calculated to render rectangles. We need to be at `origin` here though so we can
            // translate to the next `position` in each sublayer.
            //
            // We also subtract `bounds` to get the strange but useful scrolling effect as on iOS.
            let translationFromAnchorPointToOrigin = CATransform3DMakeTranslation(
                deltaFromAnchorPointToOrigin.x - bounds.origin.x,
                deltaFromAnchorPointToOrigin.y - bounds.origin.y,
                0 // If we moved (e.g.) forward to render `self`, all sublayers should start at that same zIndex
            )

            // This transform is referred to as the `parentOriginTransform` in our sublayers (see above):
            let transformAtSelfOrigin = modelViewTransform * translationFromAnchorPointToOrigin

            for sublayer in sublayers {
                renderer.transform = transformAtSelfOrigin
                (sublayer._presentation ?? sublayer).render(with: renderer, parentAbsoluteOpacity: opacity)
            }
        }

        if rendersOffscreen {
            let clip = clipsToCorners || groupMask != nil ? GPUGroupClip(
                rect: groupMask.map { clipsToCorners ? $0.frame.intersection(renderedBoundsRelativeToAnchorPoint) : $0.frame }
                    ?? renderedBoundsRelativeToAnchorPoint,
                roundedRect: renderedBoundsRelativeToAnchorPoint, cornerRadius: clipsToCorners ? cornerRadius : 0,
                maskedCorners: maskedCorners, mask: groupMask) : nil
            renderer.endOffscreenGroup(opacity: rendersAsGroup ? groupOpacity : 1, clip: clip)
        }

        // To render further siblings we need to return to our parent's transform (at its `origin`).
        renderer.transform = parentOriginTransform
        renderer.clippingRect = previousClippingRect
    }

    /// `contents` stretched by its `contentsCenter`: the corners keep their size (shrunk together when they don't fit), the edges
    /// stretch along one axis and the centre along both. Not snapped: snapping each slice on its own would open gaps between them.
    @MainActor
    private func renderNineSlice(_ image: CGImage, in rect: CGRect, opacity: Float, renderer: GPURenderer) {
        let center = contentsCenter
        func slices(length: CGFloat, centerStart: CGFloat, centerEnd: CGFloat, from start: CGFloat, to end: CGFloat)
            -> (source: [CGFloat], destination: [CGFloat])
        {
            let source = [0, centerStart * length, centerEnd * length, length]
            let leadingCap = source[1] / contentsScale
            let trailingCap = (length - source[2]) / contentsScale
            let capScale = min(1, (end - start) / max(leadingCap + trailingCap, .leastNonzeroMagnitude))
            return (source.map { $0 / length }, [start, start + leadingCap * capScale, end - trailingCap * capScale, end])
        }

        let columns = slices(length: CGFloat(image.width), centerStart: center.minX, centerEnd: center.maxX, from: rect.minX, to: rect.maxX)
        let rows = slices(length: CGFloat(image.height), centerStart: center.minY, centerEnd: center.maxY, from: rect.minY, to: rect.maxY)

        for row in 0 ..< 3 {
            for column in 0 ..< 3 {
                let source = CGRect(
                    x: columns.source[column], y: rows.source[row],
                    width: columns.source[column + 1] - columns.source[column], height: rows.source[row + 1] - rows.source[row])
                let destination = CGRect(
                    x: columns.destination[column], y: rows.destination[row],
                    width: columns.destination[column + 1] - columns.destination[column],
                    height: rows.destination[row + 1] - rows.destination[row])
                if source.width <= 0 || source.height <= 0 || destination.width <= 0 || destination.height <= 0 { continue }
                renderer.blit(image, in: destination, textureRect: source, opacity: opacity, snapsToPixels: false)
            }
        }
    }
}
