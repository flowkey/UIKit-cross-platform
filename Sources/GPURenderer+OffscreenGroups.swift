internal import GPUCore

extension GPURenderer {
    /// Draws into an offscreen copy of the screen until `endOffscreenGroup` composites it once.
    ///
    /// Core Animation does the same for group opacity, rounded-corner clipping and masks, so that overlapping
    /// translucent sublayers don't show through each other.
    func beginOffscreenGroup() -> Bool {
        guard
            let screenPixels = screen.pixelSize(),
            let texture = groupTexture(width: screenPixels.width, height: screenPixels.height)
        else {
            return false
        }

        let group = PassRecording(
            pass: GPUPass(target: texture, area: nil, batches: []),
            pointSize: current.pointSize,
            pixelsPerPoint: current.pixelsPerPoint,
            savedTransform: transform,
            savedClippingRect: clippingRect,
            savedMask: mask,
            firstVertex: frame.vertices.count
        )

        beginPass(group)
        return true
    }

    /// Composites the group over the part of the screen it drew into.
    ///
    /// Only that part is cleared, drawn and blended. With a `clip`, only where the clip lets it through.
    func endOffscreenGroup(opacity: Float, clip: GPUGroupClip?) {
        guard var group = endPass(), let texture = group.pass.target else {
            return
        }

        transform = group.savedTransform
        clippingRect = group.savedClippingRect
        mask = group.savedMask

        defer {
            transform = group.savedTransform
            clippingRect = group.savedClippingRect
            mask = group.savedMask
        }

        guard let drawnPixels = pixelsCovered(byVerticesFrom: group.firstVertex, in: group) else {
            return
        }

        group.pass.area = drawnPixels
        frame.passes.append(group.pass)

        let pixelsPerPoint = group.pixelsPerPoint
        let drawnRect = CGRect(
            x: CGFloat(drawnPixels.x) / pixelsPerPoint.x,
            y: CGFloat(drawnPixels.y) / pixelsPerPoint.y,
            width: CGFloat(drawnPixels.width) / pixelsPerPoint.x,
            height: CGFloat(drawnPixels.height) / pixelsPerPoint.y
        )

        guard let clip else {
            transform = CATransform3DIdentity
            mask = nil

            let size = group.pointSize
            let textureRect = CGRect(
                x: drawnRect.minX / size.width,
                y: drawnRect.minY / size.height,
                width: drawnRect.width / size.width,
                height: drawnRect.height / size.height
            )

            appendQuad(
                drawnRect,
                textureRect: textureRect,
                color: SIMD4(1, 1, 1, opacity),
                mode: GPUDrawMode(kind: .textured, options: .premultipliedTexture),
                texture: texture,
                filter: .linear
            )

            return
        }

        // The clip is drawn in the layer's coordinates, so it follows any transform. It samples the group where each
        // fragment lands on the target. The scissor keeps it to the pixels the group drew.
        let visibleRect = clippingRect?.intersection(drawnRect) ?? drawnRect
        if visibleRect.isNull || visibleRect.isEmpty || clip.rect.isNull || clip.rect.isEmpty {
            return
        }

        clippingRect = visibleRect
        mask = clip.mask

        var mode = GPUDrawMode(kind: .textured, options: [.premultipliedTexture, .sampledAtTargetPixel])
        if clip.cornerRadius > 0 {
            mode.options.insert(.roundedClip)
        }

        if mask != nil {
            mode.options.insert(.masked)
        }

        let rounded = clip.roundedRect
        let onePixel = CGPoint(x: 1 / CGFloat(texture.width), y: 1 / CGFloat(texture.height))
        appendTriangles(
            corners: Self.corners(of: clip.rect),
            textureCorners: Array(repeating: onePixel, count: 4),
            color: SIMD4(1, 1, 1, opacity),
            shapeRect: SIMD4(Float(rounded.minX), Float(rounded.minY), Float(rounded.width), Float(rounded.height)),
            shape: SIMD4(Float(clip.cornerRadius), 0, Float(clip.maskedCorners.rawValue), Float(mode.rawValue)),
            texture: texture,
            filter: .linear
        )
    }

    /// The whole target pixels the vertices from `firstVertex` on reach. Nil when they reach none.
    ///
    /// A vertex behind the viewer projects anywhere, so it counts as the whole target.
    private func pixelsCovered(byVerticesFrom firstVertex: Int, in recording: PassRecording) -> GPUPixelRectangle? {
        let targetWidth = Float((recording.pointSize.width * recording.pixelsPerPoint.x).rounded())
        let targetHeight = Float((recording.pointSize.height * recording.pixelsPerPoint.y).rounded())
        var minimum = SIMD2<Float>(repeating: .infinity)
        var maximum = SIMD2<Float>(repeating: -.infinity)

        for vertex in frame.vertices[firstVertex...] {
            let position = vertex.position
            guard position.w > 0 else {
                return GPUPixelRectangle(
                    x: 0,
                    y: 0,
                    width: Int(clamping: targetWidth),
                    height: Int(clamping: targetHeight)
                )
            }

            // Clip space has y up. The unit square has the top row first.
            let point = SIMD2((position.x / position.w + 1) / 2, (1 - position.y / position.w) / 2)
            minimum = pointwiseMin(minimum, point)
            maximum = pointwiseMax(maximum, point)
        }

        // Clip space doesn't round-trip exactly, so edges within a hundredth of a pixel of a pixel boundary are on it.
        let tolerance: Float = 0.01
        let left = max(0, (minimum.x * targetWidth + tolerance).rounded(.down))
        let top = max(0, (minimum.y * targetHeight + tolerance).rounded(.down))
        let right = min(targetWidth, (maximum.x * targetWidth - tolerance).rounded(.up))
        let bottom = min(targetHeight, (maximum.y * targetHeight - tolerance).rounded(.up))

        guard right > left, bottom > top else {
            return nil
        }

        return GPUPixelRectangle(
            x: Int(clamping: left),
            y: Int(clamping: top),
            width: Int(clamping: right - left),
            height: Int(clamping: bottom - top)
        )
    }
}
