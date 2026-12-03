extension GPURenderer {
    /// Skips the pixels that later opaque solid rectangles paint over.
    ///
    /// Filling pixels is most of a frame's work on slow phones.
    /// Each quad of `recording` that such a rectangle covers entirely collapses. A solid rectangle is cut back to what
    /// those rectangles leave uncovered.
    func collapseQuadsCoveredByLaterOpaqueRectangles(in recording: PassRecording) {
        let width = Float(recording.pointSize.width * recording.pixelsPerPoint.x)
        let height = Float(recording.pointSize.height * recording.pixelsPerPoint.y)
        var covers: [PixelBounds] = []

        for batch in recording.pass.batches.reversed() {
            let scissor = batch.scissor.map {
                PixelBounds(
                    minX: Float($0.x),
                    minY: Float($0.y),
                    maxX: Float($0.x + $0.width),
                    maxY: Float($0.y + $0.height)
                )
            }

            let lastQuadVertex = batch.firstVertex + batch.vertexCount - 6
            for firstVertex in stride(from: lastQuadVertex, through: batch.firstVertex, by: -6) {
                guard var drawn = pixelBounds(ofQuadAt: firstVertex, width: width, height: height) else {
                    continue
                }

                if let scissor {
                    drawn = drawn.intersection(scissor)
                }

                if covers.contains(where: { $0.contains(drawn.outward) }) {
                    collapseQuad(at: firstVertex)
                    continue
                }

                guard isSolidRectangle(at: firstVertex) else {
                    continue
                }

                let whole = drawn.outward
                let trimmed = whole.trimmed(by: covers)
                if trimmed.isEmpty {
                    collapseQuad(at: firstVertex)
                    continue
                }

                // Only the edges a cover moved change. The others stay where they were drawn.
                let visible = PixelBounds(
                    minX: trimmed.minX != whole.minX ? trimmed.minX : drawn.minX,
                    minY: trimmed.minY != whole.minY ? trimmed.minY : drawn.minY,
                    maxX: trimmed.maxX != whole.maxX ? trimmed.maxX : drawn.maxX,
                    maxY: trimmed.maxY != whole.maxY ? trimmed.maxY : drawn.maxY
                )

                if visible != drawn {
                    setQuad(at: firstVertex, to: visible, width: width, height: height)
                    drawn = visible
                }

                if frame.vertices[firstVertex].color.w >= 1, !drawn.inward.isEmpty {
                    covers.append(drawn.inward)
                }
            }
        }
    }

    /// The indices of the quad's six vertices. Nil when the frame doesn't hold them all.
    private func quadVertices(at firstVertex: Int) -> Range<Int>? {
        guard firstVertex >= 0, firstVertex <= frame.vertices.count - 6 else {
            return nil
        }

        return firstVertex ..< firstVertex + 6
    }

    /// Moves all six vertices of the quad onto one point, so it draws nothing.
    private func collapseQuad(at firstVertex: Int) {
        guard let quad = quadVertices(at: firstVertex) else {
            return
        }

        for index in quad {
            frame.vertices[index].position = SIMD4(0, 0, 0, 1)
        }
    }

    /// The quad's extent in the target's pixels. Nil when a vertex is behind the viewer.
    private func pixelBounds(ofQuadAt firstVertex: Int, width: Float, height: Float) -> PixelBounds? {
        guard let quad = quadVertices(at: firstVertex) else {
            return nil
        }

        var bounds = PixelBounds(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)

        for vertex in frame.vertices[quad] {
            let position = vertex.position
            guard position.w > 0 else {
                return nil
            }

            // Clip space has y up. Pixels have the top row first.
            let x = (position.x / position.w + 1) / 2 * width
            let y = (1 - position.y / position.w) / 2 * height
            bounds = PixelBounds(
                minX: min(bounds.minX, x),
                minY: min(bounds.minY, y),
                maxX: max(bounds.maxX, x),
                maxY: max(bounds.maxY, y)
            )
        }

        return bounds
    }

    /// Moves the quad's corners onto `bounds`, in pixels.
    private func setQuad(at firstVertex: Int, to bounds: PixelBounds, width: Float, height: Float) {
        guard let quad = quadVertices(at: firstVertex) else {
            return
        }

        let left = bounds.minX / width * 2 - 1
        let right = bounds.maxX / width * 2 - 1
        let top = 1 - bounds.minY / height * 2
        let bottom = 1 - bounds.maxY / height * 2
        let corners = [(left, top), (right, top), (left, bottom), (left, bottom), (right, top), (right, bottom)]

        for (index, corner) in zip(quad, corners) {
            frame.vertices[index].position = SIMD4(corner.0, corner.1, 0, 1)
        }
    }

    /// Whether the quad is an unmasked solid fill whose corners, in `appendTriangles`' order, line up with the axes.
    private func isSolidRectangle(at firstVertex: Int) -> Bool {
        guard let quad = quadVertices(at: firstVertex) else {
            return false
        }

        let solid = Float(GPUDrawMode(kind: .solid, options: []).rawValue)
        let isSolid = frame.vertices[quad].allSatisfy { $0.shape.w == solid && $0.position.w == 1 }
        guard isSolid else {
            return false
        }

        let topLeft = frame.vertices[quad.lowerBound].position
        let topRight = frame.vertices[quad.lowerBound + 1].position
        let bottomLeft = frame.vertices[quad.lowerBound + 2].position
        let bottomRight = frame.vertices[quad.lowerBound + 5].position

        let edgesAreHorizontal = topLeft.y == topRight.y && bottomLeft.y == bottomRight.y
        let edgesAreVertical = topLeft.x == bottomLeft.x && topRight.x == bottomRight.x
        return edgesAreHorizontal && edgesAreVertical
    }
}
