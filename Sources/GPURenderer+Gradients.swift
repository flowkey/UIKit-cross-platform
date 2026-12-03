extension GPURenderer {
    /// A linear gradient over `rect`, as Core Animation draws it.
    ///
    /// `startPoint` and `endPoint` are in the unit square of `rect`. Each stop's color is at its location. Colors are
    /// interpolated between stops, and constant beyond the first and last.
    func fillGradient(
        _ rect: CGRect,
        startPoint: CGPoint,
        endPoint: CGPoint,
        colors: [SIMD4<Float>],
        locations: [Float]
    ) {
        guard let firstColor = colors.first, rect.width > 0, rect.height > 0 else {
            return
        }

        let direction = CGPoint(x: endPoint.x - startPoint.x, y: endPoint.y - startPoint.y)
        let lengthSquared = direction.x * direction.x + direction.y * direction.y
        let unitSquare = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]

        func position(of point: CGPoint) -> CGFloat {
            guard lengthSquared > 0.00001 else {
                return 0
            }

            let alongDirection = (point.x - startPoint.x) * direction.x + (point.y - startPoint.y) * direction.y
            return alongDirection / lengthSquared
        }

        func color(at position: CGFloat) -> SIMD4<Float> {
            let position = Float(min(max(position, 0), 1))
            var result = firstColor

            for stop in 0 ..< min(colors.count, locations.count) - 1 where position >= locations[stop] {
                let span = max(locations[stop + 1] - locations[stop], 0.000001)
                let fraction = min(max((position - locations[stop]) / span, 0), 1)
                result = colors[stop] + (colors[stop + 1] - colors[stop]) * fraction
            }

            return result
        }

        // Between consecutive stops the color is linear in the position, which is linear on the rect. So one polygon
        // per band, with its corners' colors, draws the gradient exactly.
        var boundaries = locations.prefix(colors.count).map { CGFloat($0) }
        boundaries.insert(-.greatestFiniteMagnitude, at: 0)
        boundaries.append(.greatestFiniteMagnitude)

        for band in 0 ..< boundaries.count - 1 {
            var polygon = unitSquare
            polygon = Self.clip(polygon, keeping: { position(of: $0) - boundaries[band] })
            polygon = Self.clip(polygon, keeping: { boundaries[band + 1] - position(of: $0) })
            guard polygon.count >= 3 else {
                continue
            }

            let points = polygon.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
            let pointColors = polygon.map { color(at: position(of: $0)) }

            for corner in 1 ..< points.count - 1 {
                for index in [0, corner, corner + 1] {
                    appendVertex(
                        points[index],
                        textureCoordinate: .zero,
                        color: pointColors[index],
                        shapeRect: .zero,
                        shape: .zero
                    )
                }

                extendBatch(vertexCount: 3, texture: nil, filter: .linear)
            }
        }
    }

    /// The part of the convex `polygon` where `distance` is at least zero.
    ///
    /// This is one step of Sutherland-Hodgman clipping, against one line.
    private static func clip(_ polygon: [CGPoint], keeping distance: (CGPoint) -> CGFloat) -> [CGPoint] {
        var result: [CGPoint] = []

        for index in polygon.indices {
            let point = polygon[index]
            let next = polygon[(index + 1) % polygon.count]
            let pointDistance = distance(point)
            let nextDistance = distance(next)

            if pointDistance >= 0 {
                result.append(point)
            }

            if (pointDistance >= 0) != (nextDistance >= 0) {
                let fraction = pointDistance / (pointDistance - nextDistance)
                let crossingX = point.x + (next.x - point.x) * fraction
                let crossingY = point.y + (next.y - point.y) * fraction
                result.append(CGPoint(x: crossingX, y: crossingY))
            }
        }

        return result
    }
}
