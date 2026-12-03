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
        quadOutset: CGFloat = 0
    ) {
        let pixelsPerPoint = current.pixelsPerPoint
        let quad = rect.insetBy(dx: -quadOutset - 1 / pixelsPerPoint.x, dy: -quadOutset - 1 / pixelsPerPoint.y)
        let shapeRect = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))

        var drawMode = mode
        if mask != nil {
            drawMode.insert(.masked)
        }

        let shape = SIMD4(
            Float(cornerRadius),
            Float(edgeWidth),
            Float(maskedCorners.rawValue),
            Float(drawMode.rawValue)
        )

        appendTriangles(
            corners: Self.corners(of: quad),
            textureCorners: nil,
            color: color,
            shapeRect: shapeRect,
            shape: shape,
            texture: nil,
            filter: .linear
        )
    }

    func appendQuad(
        _ rect: CGRect,
        textureRect: CGRect,
        color: SIMD4<Float>,
        mode: GPUDrawMode,
        texture: GPUTexture?,
        filter: GPUSamplerFilter
    ) {
        var drawMode = mode
        if mask != nil {
            drawMode.insert(.masked)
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
        texture: GPUTexture?,
        filter: GPUSamplerFilter
    ) {
        for index in [0, 1, 2, 2, 1, 3] {
            appendVertex(
                corners[index],
                textureCoordinate: textureCorners?[index] ?? .zero,
                color: color,
                shapeRect: shapeRect,
                shape: shape
            )
        }

        extendBatch(vertexCount: 6, texture: texture, filter: filter)
    }

    func appendVertex(
        _ point: CGPoint,
        textureCoordinate: CGPoint,
        color: SIMD4<Float>,
        shapeRect: SIMD4<Float>,
        shape: SIMD4<Float>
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
            maskRect: maskRect ?? .zero
        )

        frame.vertices.append(vertex)
    }

    /// Adds the last `vertexCount` vertices to the current batch.
    ///
    /// A new batch starts when the textures, sampler or scissor differ.
    func extendBatch(vertexCount: Int, texture: GPUTexture?, filter: GPUSamplerFilter) {
        let maskTexture = mask?.image.texture
        let scissor = clippingRect.map { scissorRect(for: $0) }
        let firstVertex = frame.vertices.count - vertexCount

        if
            var last = current.pass.batches.last,
            last.texture === texture,
            last.mask === maskTexture,
            last.filter == filter,
            last.scissor == scissor,
            last.firstVertex + last.vertexCount == firstVertex
        {
            last.vertexCount += vertexCount
            current.pass.batches[current.pass.batches.count - 1] = last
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

    private func scissorRect(for rect: CGRect) -> GPUPixelRect {
        let pixelsPerPoint = current.pixelsPerPoint
        let minX = max(0, (rect.minX * pixelsPerPoint.x).rounded())
        let minY = max(0, (rect.minY * pixelsPerPoint.y).rounded())
        let maxX = max(minX, (rect.maxX * pixelsPerPoint.x).rounded())
        let maxY = max(minY, (rect.maxY * pixelsPerPoint.y).rounded())
        return GPUPixelRect(x: Int(minX), y: Int(minY), width: Int(maxX - minX), height: Int(maxY - minY))
    }
}
