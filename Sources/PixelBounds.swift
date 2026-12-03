/// A rectangle of the target in pixels, with the edges between pixels at whole numbers.
struct PixelBounds: Equatable {
    var minX: Float
    var minY: Float
    var maxX: Float
    var maxY: Float

    var isEmpty: Bool { maxX <= minX || maxY <= minY }

    /// Clip space doesn't round-trip exactly, so edges within this many pixels of a pixel boundary are on it.
    private static let tolerance: Float = 0.01

    /// The whole pixels any part of it touches.
    var outward: PixelBounds {
        PixelBounds(
            minX: (minX + Self.tolerance).rounded(.down),
            minY: (minY + Self.tolerance).rounded(.down),
            maxX: (maxX - Self.tolerance).rounded(.up),
            maxY: (maxY - Self.tolerance).rounded(.up)
        )
    }

    /// The whole pixels it covers completely.
    var inward: PixelBounds {
        PixelBounds(
            minX: (minX - Self.tolerance).rounded(.up),
            minY: (minY - Self.tolerance).rounded(.up),
            maxX: (maxX + Self.tolerance).rounded(.down),
            maxY: (maxY + Self.tolerance).rounded(.down)
        )
    }

    func intersection(_ other: PixelBounds) -> PixelBounds {
        PixelBounds(
            minX: max(minX, other.minX),
            minY: max(minY, other.minY),
            maxX: min(maxX, other.maxX),
            maxY: min(maxY, other.maxY)
        )
    }

    /// What `covers` leave of it.
    ///
    /// It is cut back along one axis wherever a cover spans the other axis and reaches one of its edges.
    func trimmed(by covers: [PixelBounds]) -> PixelBounds {
        var visible = self
        var changed = true

        while changed, !visible.isEmpty {
            changed = false

            for cover in covers {
                let spansX = cover.minX <= visible.minX && cover.maxX >= visible.maxX
                let spansY = cover.minY <= visible.minY && cover.maxY >= visible.maxY
                let before = visible

                if spansX, cover.minY <= visible.minY, cover.maxY > visible.minY {
                    visible.minY = cover.maxY
                }

                if spansX, cover.maxY >= visible.maxY, cover.minY < visible.maxY {
                    visible.maxY = cover.minY
                }

                if spansY, cover.minX <= visible.minX, cover.maxX > visible.minX {
                    visible.minX = cover.maxX
                }

                if spansY, cover.maxX >= visible.maxX, cover.minX < visible.maxX {
                    visible.maxX = cover.minX
                }

                if visible != before {
                    changed = true
                }
            }
        }

        return visible
    }

    func contains(_ other: PixelBounds) -> Bool {
        other.isEmpty || (other.minX >= minX && other.minY >= minY && other.maxX <= maxX && other.maxY <= maxY)
    }
}
