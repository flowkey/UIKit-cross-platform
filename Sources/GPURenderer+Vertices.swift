internal import GPUCore

extension GPURenderer {
    /// A rounded rectangle or shadow.
    ///
    /// The quad is `rect` grown by `quadOutset` and one device pixel, so the shader's anti-aliased edge has fragments
    /// on its outer side.
    func appendShape(
        _ rect: CGRect,
        mode: GPUDrawMode,
        color: SIMD4<Float>,
        cornerRadius: CGFloat,
        edgeWidth: CGFloat,
        maskedCorners: CACornerMask,
        quadOutset: CGFloat,
        hole: (rect: CGRect, cornerRadius: CGFloat)? = nil
    ) {
        let pixelsPerPoint = current.pixelsPerPoint
        let quad = rect.insetBy(dx: -quadOutset - 1 / pixelsPerPoint.x, dy: -quadOutset - 1 / pixelsPerPoint.y)
        let shapeRect = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))

        var drawMode = mode
        if mask != nil {
            drawMode.options.insert(.masked)
        }

        let shape = SIMD4(
            Float(cornerRadius),
            Float(edgeWidth),
            Float(maskedCorners.rawValue),
            Float(drawMode.rawValue)
        )

        let holeRect = hole.map {
            SIMD4(Float($0.rect.minX), Float($0.rect.minY), Float($0.rect.width), Float($0.rect.height))
        }

        let holeCornerRadius = CGPoint(x: hole?.cornerRadius ?? 0, y: 0)

        appendTriangles(
            corners: Self.corners(of: quad),
            textureCorners: Array(repeating: holeCornerRadius, count: 4),
            color: color,
            shapeRect: shapeRect,
            shape: shape,
            holeRect: holeRect ?? .zero,
            texture: nil,
            filter: .linear
        )
    }

    func appendQuad(
        _ rect: CGRect,
        textureRect: CGRect,
        color: SIMD4<Float>,
        mode: GPUDrawMode,
        texture: GPUPlatformDevice.Texture?,
        filter: GPUSamplerFilter
    ) {
        var drawMode = mode
        if mask != nil {
            drawMode.options.insert(.masked)
        }

        appendTriangles(
            corners: Self.corners(of: rect),
            textureCorners: Self.corners(of: textureRect),
            color: color,
            shapeRect: .zero,
            shape: SIMD4(0, 0, 0, Float(drawMode.rawValue)),
            texture: texture,
            filter: filter
        )
    }

    /// Top left, top right, bottom left, bottom right.
    static func corners(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
    }

    /// Two triangles over four corners in the order of `corners(of:)`.
    func appendTriangles(
        corners: [CGPoint],
        textureCorners: [CGPoint]?,
        color: SIMD4<Float>,
        shapeRect: SIMD4<Float>,
        shape: SIMD4<Float>,
        holeRect: SIMD4<Float> = .zero,
        texture: GPUPlatformDevice.Texture?,
        filter: GPUSamplerFilter
    ) {
        for index in [0, 1, 2, 2, 1, 3] {
            appendVertex(
                corners[index],
                textureCoordinate: textureCorners?[index] ?? .zero,
                color: color,
                shapeRect: shapeRect,
                shape: shape,
                holeRect: holeRect
            )
        }

        extendBatch(vertexCount: 6, texture: texture, filter: filter)
    }

    func appendVertex(
        _ point: CGPoint,
        textureCoordinate: CGPoint,
        color: SIMD4<Float>,
        shapeRect: SIMD4<Float>,
        shape: SIMD4<Float>,
        holeRect: SIMD4<Float> = .zero
    ) {
        let x = Float(point.x)
        let y = Float(point.y)
        let transformedX = transform.m11 * x + transform.m21 * y + transform.m41
        let transformedY = transform.m12 * x + transform.m22 * y + transform.m42
        let transformedW = transform.m14 * x + transform.m24 * y + transform.m44

        // Points to clip space, with y up. The backends map clip space onto their targets top row first.
        let size = current.pointSize
        let clipX = transformedX * 2 / Float(size.width) - transformedW
        let clipY = transformedW - transformedY * 2 / Float(size.height)
        let position = SIMD4(clipX, clipY, 0, transformedW)

        let maskFrame = mask?.frame
        let maskRect = maskFrame.map { SIMD4(Float($0.minX), Float($0.minY), Float($0.width), Float($0.height)) }
        let vertex = GPUVertex(
            position: position,
            localAndTexture: SIMD4(x, y, Float(textureCoordinate.x), Float(textureCoordinate.y)),
            color: color,
            shapeRect: shapeRect,
            shape: shape,
            maskRect: maskRect ?? .zero,
            holeRect: holeRect
        )

        frame.vertices.append(vertex)
    }

    /// Adds the last `vertexCount` vertices to the current batch.
    ///
    /// A new batch starts when the textures, sampler or scissor differ.
    func extendBatch(vertexCount: Int, texture: GPUPlatformDevice.Texture?, filter: GPUSamplerFilter) {
        let maskTexture = mask?.image.texture
        let scissor = clippingRect.map { scissorRectangle(for: $0) }
        let firstVertex = frame.vertices.count - vertexCount

        if
            let lastIndex = current.pass.batches.indices.last,
            let last = current.pass.batches.last,
            last.texture === texture,
            last.mask === maskTexture,
            last.filter == filter,
            last.scissor == scissor,
            last.firstVertex + last.vertexCount == firstVertex
        {
            current.pass.batches[lastIndex].vertexCount += vertexCount
        } else {
            let batch = GPUBatch(
                texture: texture,
                mask: maskTexture,
                filter: filter,
                scissor: scissor,
                firstVertex: firstVertex,
                vertexCount: vertexCount
            )

            current.pass.batches.append(batch)
        }
    }

    /// `rectangle` in the target's whole pixels, kept within the target.
    ///
    /// Layer geometry can be infinite. Its edges are held to `Int32`'s range, so the pixel arithmetic can't overflow.
    private func scissorRectangle(for rectangle: CGRect) -> GPUPixelRectangle {
        let pixelsPerPoint = current.pixelsPerPoint
        let left = Int(Int32(clamping: (rectangle.minX * pixelsPerPoint.x).rounded()))
        let top = Int(Int32(clamping: (rectangle.minY * pixelsPerPoint.y).rounded()))
        let right = Int(Int32(clamping: (rectangle.maxX * pixelsPerPoint.x).rounded()))
        let bottom = Int(Int32(clamping: (rectangle.maxY * pixelsPerPoint.y).rounded()))

        let pixels = GPUPixelRectangle(x: left, y: top, width: max(right - left, 0), height: max(bottom - top, 0))

        let target = GPUPixelRectangle(
            x: 0,
            y: 0,
            width: Int(Int32(clamping: (current.pointSize.width * pixelsPerPoint.x).rounded())),
            height: Int(Int32(clamping: (current.pointSize.height * pixelsPerPoint.y).rounded()))
        )

        return pixels.intersection(target)
    }
}
