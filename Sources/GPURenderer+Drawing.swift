extension GPURenderer {
    func fill(_ rect: CGRect, with color: UIColor, cornerRadius: CGFloat, maskedCorners: CACornerMask) {
        guard cornerRadius >= 1 else {
            appendQuad(
                rect,
                textureRect: .zero,
                color: color.straightColor,
                mode: GPUDrawMode(kind: .solid, options: []),
                texture: nil,
                filter: .linear
            )

            return
        }

        // A border at least half the smaller side leaves no hole, so this draws a solid fill.
        let snapped = pixelSnapped(rect)
        appendShape(
            snapped,
            mode: GPUDrawMode(kind: .roundedRect, options: []),
            color: color.straightColor,
            cornerRadius: cornerRadius,
            edgeWidth: max(snapped.width, snapped.height),
            maskedCorners: maskedCorners,
            quad: quad(around: snapped, outset: 0)
        )
    }

    /// The border drawn inside `rect`, as CSS and iOS borders are.
    func outline(
        _ rect: CGRect,
        lineColor: UIColor,
        lineThickness: CGFloat,
        cornerRadius: CGFloat,
        maskedCorners: CACornerMask
    ) {
        let snapped = pixelSnapped(rect)
        appendShape(
            snapped,
            mode: GPUDrawMode(kind: .roundedRect, options: []),
            color: lineColor.straightColor,
            cornerRadius: max(cornerRadius, 0),
            edgeWidth: lineThickness,
            maskedCorners: maskedCorners,
            quad: quad(around: snapped, outset: 0)
        )
    }

    /// A feathered drop shadow.
    ///
    /// It is opaque inside `shapeRect` and fades to zero over `blurRadius` outside it. It also fades in over the same
    /// distance inside the edge.
    ///
    /// With `cutOutOf`, the blurred `shapeRect` is a hole in that rectangle instead, whose own edge stays sharp.
    func shadow(
        _ shapeRect: CGRect,
        color: UIColor,
        cornerRadius: CGFloat,
        maskedCorners: CACornerMask,
        blurRadius: CGFloat,
        cutOutOf outerRect: CGRect? = nil
    ) {
        appendShape(
            shapeRect,
            mode: GPUDrawMode(kind: .shadow, options: outerRect == nil ? [] : .inverted),
            color: color.straightColor,
            cornerRadius: cornerRadius,
            edgeWidth: blurRadius,
            maskedCorners: maskedCorners,
            quad: outerRect ?? quad(around: shapeRect, outset: blurRadius)
        )
    }

    func lines(
        _ segments: [(from: CGPoint, to: CGPoint)],
        offsetBy offset: CGPoint,
        color: UIColor,
        lineThickness: CGFloat
    ) {
        let halfThickness = lineThickness / 2
        let lineQuads = segments.lazy.compactMap { segment -> StrokeQuad? in
            let deltaX = segment.to.x - segment.from.x
            let deltaY = segment.to.y - segment.from.y
            let length = (deltaX * deltaX + deltaY * deltaY).squareRoot()
            guard length > 0 else {
                return nil
            }

            let normal = CGPoint(x: -deltaY / length * halfThickness, y: deltaX / length * halfThickness)
            return StrokeQuad(
                topLeft: segment.from + normal,
                topRight: segment.to + normal,
                bottomLeft: segment.from - normal,
                bottomRight: segment.to - normal
            )
        }

        quads(lineQuads, offsetBy: offset, color: color)
    }

    func quads(_ quads: some Sequence<StrokeQuad>, offsetBy offset: CGPoint, color: UIColor) {
        let straightColor = color.straightColor
        let drawMode = GPUDrawMode(kind: .solid, options: mask == nil ? [] : .masked)

        for quad in quads {
            appendTriangles(
                corners: [
                    quad.topLeft + offset,
                    quad.topRight + offset,
                    quad.bottomLeft + offset,
                    quad.bottomRight + offset,
                ],
                textureCorners: nil,
                color: straightColor,
                shapeRect: .zero,
                shape: SIMD4(0, 0, 0, Float(drawMode.rawValue)),
                texture: nil,
                filter: .linear
            )
        }
    }

    /// The whole texture, in the unit square `textureRect` spans.
    static let wholeTexture = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Draws the part of `image` in `textureRect` over `rect`, in layer coordinates.
    ///
    /// `textureRect` spans 0...1 on both axes. With `snapsToPixels`, a quad that is untransformed, or only translated
    /// and scaled, lands on whole device pixels, which keeps text crisp.
    func blit(
        _ image: CGImage,
        in rect: CGRect,
        textureRect: CGRect,
        opacity: Float,
        snapsToPixels: Bool
    ) {
        guard let texture = image.texture else {
            return
        }

        blit(
            texture,
            isPremultiplied: image.isPremultiplied,
            filter: image.samplerFilter,
            in: rect,
            textureRect: textureRect,
            opacity: opacity,
            snapsToPixels: snapsToPixels
        )
    }

    func blit(
        _ texture: GPUPlatformDevice.Texture,
        isPremultiplied: Bool,
        filter: GPUSamplerFilter,
        in rect: CGRect,
        textureRect: CGRect,
        opacity: Float,
        snapsToPixels: Bool
    ) {
        var mode = GPUDrawMode(kind: .textured, options: [])
        if isPremultiplied {
            mode.options.insert(.premultipliedTexture)
        }

        appendQuad(
            snapsToPixels ? pixelSnapped(rect) : rect,
            textureRect: textureRect,
            color: SIMD4(1, 1, 1, opacity),
            mode: mode,
            texture: texture,
            filter: filter
        )
    }
}
