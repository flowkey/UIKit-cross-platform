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
        if isHidden || opacity < 0.01 {
            return
        }

        // `position`, in the parent's coordinates, is `anchorPoint` in this layer's coordinates.
        // Rectangles are drawn from there, so they often start at a negative origin.
        let parentOriginTransform = renderer.transform
        let translationToPosition = CATransform3DMakeTranslation(position.x, position.y, zPosition)
        let modelViewTransform = parentOriginTransform * translationToPosition * self.transform

        // The top left of the bounds, in `bounds.size` units around `anchorPoint`.
        let deltaFromAnchorPointToOrigin = CGPoint(
            x: -(bounds.width * anchorPoint.x),
            y: -(bounds.height * anchorPoint.y)
        )

        let renderedBoundsRelativeToAnchorPoint = CGRect(origin: deltaFromAnchorPointToOrigin, size: bounds.size)

        let absoluteFrame = renderedBoundsRelativeToAnchorPoint.applying(modelViewTransform)
        guard absoluteFrame.intersects(UIScreen.main.bounds) else {
            return
        }

        self.hasBeenRenderedInThisPartOfOverallLayerHierarchy = true
        renderer.transform = modelViewTransform

        // MARK: Masking / clipping rect

        let previousClippingRect = renderer.clippingRect

        if masksToBounds {
            renderer.clippingRect = previousClippingRect?.intersection(absoluteFrame) ?? absoluteFrame
        }

        // Group opacity, rounded-corner clipping and masks apply to the sublayers too, as in Core Animation.
        // The layer is then drawn offscreen and composited once.
        let hasSublayers = sublayers?.isEmpty == false
        let groupOpacity = opacity
        let rendersAsGroup = allowsGroupOpacity && self.opacity < 1 && hasSublayers
        let clipsToCorners = masksToBounds && cornerRadius > 0 && (hasSublayers || contents != nil)
        let needsOffscreenGroup = rendersAsGroup || clipsToCorners || (mask != nil && hasSublayers)
        let rendersOffscreen = needsOffscreenGroup && renderer.beginOffscreenGroup()
        if rendersOffscreen, rendersAsGroup {
            opacity = 1
        }

        var groupMask: (image: CGImage, frame: CGRect)?

        if let mask {
            // The mask's frame is in this layer's bounds coordinates, so it goes through the layer's transform.
            let maskFrame = (mask._presentation ?? mask).frame
            let maskAbsoluteFrame = maskFrame.offsetBy(deltaFromAnchorPointToOrigin).applying(modelViewTransform)

            // With both `masksToBounds` and `mask`, the previous clipping rect would constrain the area less.
            renderer.clippingRect = renderer.clippingRect?.intersection(maskAbsoluteFrame) ?? maskAbsoluteFrame

            // The mask isn't in the sublayer tree, so it is displayed here to fill its `contents`.
            // Only its `contents` apply: a mask's own background color, border or sublayers are not drawn.
            if mask.contentsScale != contentsScale {
                mask.contentsScale = contentsScale
            }

            if mask.needsDisplay() {
                mask.display()
                mask._needsDisplay = false
            }

            if let maskContents = mask.contents {
                let layerMask = (image: maskContents, frame: maskFrame.offsetBy(deltaFromAnchorPointToOrigin))
                if rendersOffscreen {
                    groupMask = layerMask
                } else {
                    renderer.mask = layerMask
                }
            }
        }

        // A feathered fill behind the layer's background, as Core Animation draws a layer's shadow.
        // It follows `shadowPath` when set, in the layer's coordinates, and the layer's rounded bounds otherwise.
        let shadowAlpha = shadowColor == nil ? 0 : shadowOpacity * opacity
        if let shadowColor, shadowAlpha > 0.01 {
            let shadowPathRect = shadowPath?.boundingBox.offsetBy(deltaFromAnchorPointToOrigin)
            let shadowShape = shadowPathRect ?? renderedBoundsRelativeToAnchorPoint
            renderer.shadow(
                shadowShape.offsetBy(CGPoint(x: shadowOffset.width, y: shadowOffset.height)),
                color: shadowColor.withAlphaComponent(CGFloat(shadowAlpha)),
                cornerRadius: shadowPath?.cornerRadius ?? cornerRadius,
                maskedCorners: shadowPath == nil ? maskedCorners : .all,
                blurRadius: shadowRadius
            )
        }

        if let backgroundColor {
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
                lineColor: borderColor.multiplyingAlpha(by: opacity),
                lineThickness: borderWidth,
                cornerRadius: cornerRadius,
                maskedCorners: maskedCorners
            )
        }

        if needsDisplay() {
            display()
            _needsDisplay = false
        }

        if let contents {
            if contentsCenter != .defaultContentsCenter, contentsGravity == .resize {
                renderNineSlice(contents, in: renderedBoundsRelativeToAnchorPoint, opacity: opacity, renderer: renderer)
            } else {
                let gravity = ContentsGravityTransformation(for: self)
                let size = CGSize(
                    width: CGFloat(contents.width) * gravity.scale.width / contentsScale,
                    height: CGFloat(contents.height) * gravity.scale.height / contentsScale
                )

                // The contents' anchor point sits at the gravity's offset from this layer's anchor point.
                let origin = CGPoint(
                    x: gravity.offset.x - size.width * anchorPoint.x,
                    y: gravity.offset.y - size.height * anchorPoint.y
                )

                renderer.blit(contents, in: CGRect(origin: origin, size: size), opacity: opacity)
            }
        }

        renderContent(at: deltaFromAnchorPointToOrigin - bounds.origin, opacity: opacity, renderer: renderer)
        renderer.mask = nil

        if let sublayers {
            // Sublayer positions are relative to this layer's origin, minus `bounds.origin` for iOS's scrolling effect.
            // A sublayer starts at the same z position as this layer.
            let translationFromAnchorPointToOrigin = CATransform3DMakeTranslation(
                deltaFromAnchorPointToOrigin.x - bounds.origin.x,
                deltaFromAnchorPointToOrigin.y - bounds.origin.y,
                0
            )

            // The sublayers' `parentOriginTransform`.
            let transformAtSelfOrigin = modelViewTransform * translationFromAnchorPointToOrigin

            for sublayer in sublayers {
                renderer.transform = transformAtSelfOrigin
                (sublayer._presentation ?? sublayer).render(with: renderer, parentAbsoluteOpacity: opacity)
            }
        }

        if rendersOffscreen {
            let groupMaskFrame = groupMask?.frame
            let cornerClippedMaskFrame = groupMaskFrame?.intersection(renderedBoundsRelativeToAnchorPoint)
            let maskClipRect = clipsToCorners ? cornerClippedMaskFrame : groupMaskFrame

            let clip: GPUGroupClip? = if clipsToCorners || groupMask != nil {
                GPUGroupClip(
                    rect: maskClipRect ?? renderedBoundsRelativeToAnchorPoint,
                    roundedRect: renderedBoundsRelativeToAnchorPoint,
                    cornerRadius: clipsToCorners ? cornerRadius : 0,
                    maskedCorners: maskedCorners,
                    mask: groupMask
                )
            } else {
                nil
            }

            renderer.endOffscreenGroup(opacity: rendersAsGroup ? groupOpacity : 1, clip: clip)
        }

        // Further siblings draw from the parent's origin.
        renderer.transform = parentOriginTransform
        renderer.clippingRect = previousClippingRect
    }

    /// `contents` stretched by its `contentsCenter`.
    ///
    /// The corners keep their size, shrunk together when they don't fit.
    /// The edges stretch along one axis and the center along both.
    /// Slices aren't snapped to pixels, since snapping each on its own would open gaps between them.
    @MainActor
    private func renderNineSlice(_ image: CGImage, in rect: CGRect, opacity: Float, renderer: GPURenderer) {
        let center = contentsCenter

        func slices(
            length: CGFloat,
            centerStart: CGFloat,
            centerEnd: CGFloat,
            from start: CGFloat,
            to end: CGFloat
        ) -> (source: [CGFloat], destination: [CGFloat]) {
            let source = [0, centerStart * length, centerEnd * length, length]
            let leadingCap = source[1] / contentsScale
            let trailingCap = (length - source[2]) / contentsScale
            let capScale = min(1, (end - start) / max(leadingCap + trailingCap, .leastNonzeroMagnitude))
            let destination = [start, start + leadingCap * capScale, end - trailingCap * capScale, end]
            return (source.map { $0 / length }, destination)
        }

        let columns = slices(
            length: CGFloat(image.width),
            centerStart: center.minX,
            centerEnd: center.maxX,
            from: rect.minX,
            to: rect.maxX
        )

        let rows = slices(
            length: CGFloat(image.height),
            centerStart: center.minY,
            centerEnd: center.maxY,
            from: rect.minY,
            to: rect.maxY
        )

        for row in 0 ..< 3 {
            for column in 0 ..< 3 {
                let source = CGRect(
                    x: columns.source[column],
                    y: rows.source[row],
                    width: columns.source[column + 1] - columns.source[column],
                    height: rows.source[row + 1] - rows.source[row]
                )

                let destination = CGRect(
                    x: columns.destination[column],
                    y: rows.destination[row],
                    width: columns.destination[column + 1] - columns.destination[column],
                    height: rows.destination[row + 1] - rows.destination[row]
                )

                if source.width <= 0 || source.height <= 0 || destination.width <= 0 || destination.height <= 0 {
                    continue
                }

                renderer.blit(image, in: destination, textureRect: source, opacity: opacity, snapsToPixels: false)
            }
        }
    }
}
