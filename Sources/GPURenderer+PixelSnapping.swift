extension GPURenderer {
    /// `rect` with its edges on the target's pixel grid, when `transform` only translates and scales.
    ///
    /// Otherwise `rect` is returned unchanged. Snapping in screen space, with the current translation folded in, keeps
    /// abutting shapes on the same line wherever they sit.
    func pixelSnapped(_ rect: CGRect) -> CGRect {
        guard
            transform.m12 == 0,
            transform.m21 == 0,
            transform.m14 == 0,
            transform.m24 == 0,
            transform.m44 == 1,
            transform.m11 != 0,
            transform.m22 != 0
        else {
            return rect
        }

        let pixelsPerPoint = current.pixelsPerPoint

        func snap(_ value: CGFloat, scale: Float, translation: Float, pixelsPerPoint: CGFloat) -> CGFloat {
            let onScreen = value * CGFloat(scale) + CGFloat(translation)
            let snappedOnScreen = (onScreen * pixelsPerPoint).rounded() / pixelsPerPoint
            return (snappedOnScreen - CGFloat(translation)) / CGFloat(scale)
        }

        let left = snap(rect.minX, scale: transform.m11, translation: transform.m41, pixelsPerPoint: pixelsPerPoint.x)
        let right = snap(rect.maxX, scale: transform.m11, translation: transform.m41, pixelsPerPoint: pixelsPerPoint.x)
        let top = snap(rect.minY, scale: transform.m22, translation: transform.m42, pixelsPerPoint: pixelsPerPoint.y)
        let bottom = snap(rect.maxY, scale: transform.m22, translation: transform.m42, pixelsPerPoint: pixelsPerPoint.y)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
