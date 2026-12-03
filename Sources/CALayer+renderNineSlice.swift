extension CALayer {
    /// `contents` stretched by its `contentsCenter`.
    ///
    /// The corners keep their size, shrunk together when they don't fit.
    /// The edges stretch along one axis and the center along both.
    /// Slices aren't snapped to pixels, since snapping each on its own would open gaps between them.
    @MainActor
    func renderNineSlice(_ image: CGImage, in rect: CGRect, opacity: Float, renderer: GPURenderer) {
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
