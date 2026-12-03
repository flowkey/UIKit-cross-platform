/// Records what the layer tree draws in a frame (`GPUFrame`) and hands it to the GPU device.
///
/// Positions go through the current `transform`, from layer coordinates to the target's points, and then through an
/// orthographic projection onto the target. The shader evaluates shapes and masks in layer coordinates.
@MainActor
final class GPURenderer {
    let device: GPUDevice

    /// Layer coordinates to the target's points.
    var transform = CATransform3DIdentity
    /// In the target's points. Nil draws everywhere.
    var clippingRect: CGRect?
    /// The image whose alpha multiplies what is drawn, and its frame in layer coordinates.
    var mask: (image: CGImage, frame: CGRect)?

    private var frame = GPUFrame()
    /// The pass being recorded last, and those it interrupted.
    private var passes: [PassRecording] = []

    /// Offscreen textures for group opacity, reused across frames. Each group in a frame gets its own.
    private var groupTextures: [GPUTexture] = []
    private var groupTexturesInUse = 0

    private struct PassRecording {
        var pass: GPUPass
        /// The target's size in the points `transform` maps to.
        var pointSize: CGSize
        var pixelsPerPoint: (x: CGFloat, y: CGFloat)

        var savedTransform: CATransform3D
        var savedClippingRect: CGRect?
        var savedMask: (image: CGImage, frame: CGRect)?

        /// The first of the frame's vertices recorded into this pass.
        var firstVertex = 0
    }

    init(device: GPUDevice) {
        self.device = device
    }

    private var current: PassRecording {
        get { passes[passes.count - 1] }
        set { passes[passes.count - 1] = newValue }
    }

    var pixelsPerPoint: (x: CGFloat, y: CGFloat) { current.pixelsPerPoint }

    /// Starts a frame into the screen, which shows `pointSize` points.
    ///
    /// Returns false while the device has no screen to draw into.
    func beginFrame(pointSize: CGSize) -> Bool {
        guard let screenPixels = device.screenPixelSize, pointSize.width > 0, pointSize.height > 0 else {
            return false
        }

        frame = GPUFrame()
        groupTexturesInUse = 0
        transform = CATransform3DIdentity
        clippingRect = nil
        mask = nil

        let pixelsPerPoint = (
            CGFloat(screenPixels.width) / pointSize.width,
            CGFloat(screenPixels.height) / pointSize.height
        )

        let screen = PassRecording(
            pass: GPUPass(target: nil),
            pointSize: pointSize,
            pixelsPerPoint: pixelsPerPoint,
            savedTransform: transform,
            savedClippingRect: nil,
            savedMask: nil
        )

        passes = [screen]
        return true
    }

    /// Draws the recorded frame. Returns false when the screen could not be drawn.
    func endFrame() -> Bool {
        guard let screen = passes.popLast() else {
            return false
        }

        frame.passes.append(screen.pass)
        collapseQuadsCoveredByLaterOpaqueRectangles(in: screen)

        defer { frame = GPUFrame() }
        return device.draw(frame)
    }

    // MARK: Occlusion

    /// Skips the pixels that later opaque solid rectangles paint over.
    ///
    /// Filling pixels is most of a frame's work on slow phones.
    /// Each quad of `recording` that such a rectangle covers entirely collapses. A solid rectangle is cut back to what
    /// those rectangles leave uncovered.
    private func collapseQuadsCoveredByLaterOpaqueRectangles(in recording: PassRecording) {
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

    /// Moves all six vertices of the quad onto one point, so it draws nothing.
    private func collapseQuad(at firstVertex: Int) {
        for index in firstVertex ..< firstVertex + 6 {
            frame.vertices[index].position = SIMD4(0, 0, 0, 1)
        }
    }

    /// The quad's extent in the target's pixels. Nil when a vertex is behind the viewer.
    private func pixelBounds(ofQuadAt firstVertex: Int, width: Float, height: Float) -> PixelBounds? {
        var bounds = PixelBounds(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)

        for vertex in frame.vertices[firstVertex ..< firstVertex + 6] {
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
        let left = bounds.minX / width * 2 - 1
        let right = bounds.maxX / width * 2 - 1
        let top = 1 - bounds.minY / height * 2
        let bottom = 1 - bounds.maxY / height * 2
        let corners = [(left, top), (right, top), (left, bottom), (left, bottom), (right, top), (right, bottom)]

        for (index, corner) in corners.enumerated() {
            frame.vertices[firstVertex + index].position = SIMD4(corner.0, corner.1, 0, 1)
        }
    }

    /// Whether the quad is an unmasked solid fill whose corners, in `appendTriangles`' order, line up with the axes.
    private func isSolidRectangle(at firstVertex: Int) -> Bool {
        let quad = frame.vertices[firstVertex ..< firstVertex + 6]
        let isSolid = quad.allSatisfy { Int($0.shape.w) == GPUDrawMode.solid.rawValue && $0.position.w == 1 }
        guard isSolid else {
            return false
        }

        let topLeft = quad[firstVertex].position
        let topRight = quad[firstVertex + 1].position
        let bottomLeft = quad[firstVertex + 2].position
        let bottomRight = quad[firstVertex + 5].position

        let edgesAreHorizontal = topLeft.y == topRight.y && bottomLeft.y == bottomRight.y
        let edgesAreVertical = topLeft.x == bottomLeft.x && topRight.x == bottomRight.x
        return edgesAreHorizontal && edgesAreVertical
    }

    // MARK: Offscreen passes

    /// Draws into an offscreen copy of the screen until `endOffscreenGroup` composites it once.
    ///
    /// Core Animation does the same for group opacity, rounded-corner clipping and masks, so that overlapping
    /// translucent sublayers don't show through each other.
    func beginOffscreenGroup() -> Bool {
        guard
            let screenPixels = device.screenPixelSize,
            let texture = groupTexture(width: screenPixels.width, height: screenPixels.height)
        else {
            return false
        }

        let screen = current
        let group = PassRecording(
            pass: GPUPass(target: texture),
            pointSize: screen.pointSize,
            pixelsPerPoint: screen.pixelsPerPoint,
            savedTransform: transform,
            savedClippingRect: clippingRect,
            savedMask: mask,
            firstVertex: frame.vertices.count
        )

        passes.append(group)
        return true
    }

    /// Composites the group over the part of the screen it drew into.
    ///
    /// Only that part is cleared, drawn and blended. With a `clip`, only where the clip lets it through.
    func endOffscreenGroup(opacity: Float, clip: GPUGroupClip? = nil) {
        guard passes.count > 1, var group = passes.popLast(), let texture = group.pass.target else {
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
                mode: [.textured, .premultipliedTexture],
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

        var mode: GPUDrawMode = [.textured, .premultipliedTexture, .sampledAtTargetPixel]
        if clip.cornerRadius > 0 {
            mode.insert(.roundedClip)
        }

        if mask != nil {
            mode.insert(.masked)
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
    private func pixelsCovered(byVerticesFrom firstVertex: Int, in recording: PassRecording) -> GPUPixelRect? {
        let targetWidth = Float((recording.pointSize.width * recording.pixelsPerPoint.x).rounded())
        let targetHeight = Float((recording.pointSize.height * recording.pixelsPerPoint.y).rounded())
        var minimum = SIMD2<Float>(repeating: .infinity)
        var maximum = SIMD2<Float>(repeating: -.infinity)

        for vertex in frame.vertices[firstVertex...] {
            let position = vertex.position
            guard position.w > 0 else {
                return GPUPixelRect(x: 0, y: 0, width: Int(targetWidth), height: Int(targetHeight))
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

        return GPUPixelRect(x: Int(left), y: Int(top), width: Int(right - left), height: Int(bottom - top))
    }

    /// Frees the group opacity textures, which the next group makes again.
    ///
    /// Nothing draws while the app is in the background.
    func freeOffscreenTextures() {
        groupTextures.removeAll()
        device.freeReleasedResources()
    }

    private func groupTexture(width: Int, height: Int) -> GPUTexture? {
        defer { groupTexturesInUse += 1 }

        if groupTexturesInUse < groupTextures.count {
            let existing = groupTextures[groupTexturesInUse]
            if existing.width == width, existing.height == height {
                return existing
            }
        }

        let texture = device.makeTexture(
            width: width,
            height: height,
            format: .rgba8,
            mipmapped: false,
            isRenderTarget: true,
            pixels: nil,
            bytesPerRow: 0
        )

        guard let texture else {
            return nil
        }

        if groupTexturesInUse < groupTextures.count {
            groupTextures[groupTexturesInUse] = texture
        } else {
            groupTextures.append(texture)
        }

        return texture
    }

    /// Draws `body` into `image`, which was made with `CGImage(width:height:)`, to build a layer's cached `contents`.
    ///
    /// The image is cleared first, and drawn in its own pixels with no transform, clip or mask. The pass runs before
    /// the frame's screen pass.
    func drawIntoTexture(_ image: CGImage, _ body: () -> Void) {
        guard let texture = image.texture, !passes.isEmpty else {
            return
        }

        let recording = PassRecording(
            pass: GPUPass(target: texture),
            pointSize: CGSize(width: image.width, height: image.height),
            pixelsPerPoint: (1, 1),
            savedTransform: transform,
            savedClippingRect: clippingRect,
            savedMask: mask
        )

        passes.append(recording)
        transform = CATransform3DIdentity
        clippingRect = nil
        mask = nil

        body()

        let recorded = passes.removeLast()
        frame.passes.append(recorded.pass)
        transform = recorded.savedTransform
        clippingRect = recorded.savedClippingRect
        mask = recorded.savedMask
    }

    // MARK: Drawing

    func fill(_ rect: CGRect, with color: UIColor, cornerRadius: CGFloat, maskedCorners: CACornerMask = .all) {
        guard cornerRadius >= 1 else {
            appendQuad(
                rect,
                textureRect: .zero,
                color: color.straightColor,
                mode: .solid,
                texture: nil,
                filter: .linear
            )

            return
        }

        // A border at least half the smaller side leaves no hole, so this draws a solid fill.
        let snapped = pixelSnapped(rect)
        appendShape(
            snapped,
            mode: .roundedRect,
            color: color.straightColor,
            cornerRadius: cornerRadius,
            edgeWidth: max(snapped.width, snapped.height),
            maskedCorners: maskedCorners
        )
    }

    /// The border drawn inside `rect`, as CSS and iOS borders are.
    func outline(
        _ rect: CGRect,
        lineColor: UIColor,
        lineThickness: CGFloat,
        cornerRadius: CGFloat,
        maskedCorners: CACornerMask = .all
    ) {
        appendShape(
            pixelSnapped(rect),
            mode: .roundedRect,
            color: lineColor.straightColor,
            cornerRadius: max(cornerRadius, 0),
            edgeWidth: lineThickness,
            maskedCorners: maskedCorners
        )
    }

    /// A feathered drop shadow.
    ///
    /// It is opaque inside `shapeRect` and fades to zero over `blurRadius` outside it. It also fades in over the same
    /// distance inside the edge.
    func shadow(
        _ shapeRect: CGRect,
        color: UIColor,
        cornerRadius: CGFloat,
        maskedCorners: CACornerMask = .all,
        blurRadius: CGFloat
    ) {
        appendShape(
            shapeRect,
            mode: .shadow,
            color: color.straightColor,
            cornerRadius: cornerRadius,
            edgeWidth: blurRadius,
            maskedCorners: maskedCorners,
            quadOutset: blurRadius
        )
    }

    func lines(
        _ segments: [(from: CGPoint, to: CGPoint)],
        offsetBy offset: CGPoint,
        color: UIColor,
        lineThickness: CGFloat
    ) {
        let straightColor = color.straightColor
        let halfThickness = lineThickness / 2

        for segment in segments {
            let from = segment.from + offset
            let to = segment.to + offset
            let deltaX = to.x - from.x
            let deltaY = to.y - from.y
            let length = (deltaX * deltaX + deltaY * deltaY).squareRoot()
            guard length > 0 else {
                continue
            }

            let normal = CGPoint(x: -deltaY / length * halfThickness, y: deltaX / length * halfThickness)
            appendTriangles(
                corners: [from + normal, to + normal, from - normal, to - normal],
                textureCorners: nil,
                color: straightColor,
                shapeRect: .zero,
                shape: SIMD4(0, 0, 0, 0),
                texture: nil,
                filter: .linear
            )
        }
    }

    /// Draws the part of `image` in `textureRect` over `rect`, in layer coordinates.
    ///
    /// `textureRect` spans 0...1 on both axes. With `snapsToPixels`, a quad that is untransformed, or only translated
    /// and scaled, lands on whole device pixels, which keeps text crisp.
    func blit(
        _ image: CGImage,
        in rect: CGRect,
        textureRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        opacity: Float,
        snapsToPixels: Bool = true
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
        _ texture: GPUTexture,
        isPremultiplied: Bool,
        filter: GPUSamplerFilter,
        in rect: CGRect,
        textureRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        opacity: Float,
        snapsToPixels: Bool = true
    ) {
        var mode: GPUDrawMode = .textured
        if isPremultiplied {
            mode.insert(.premultipliedTexture)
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

    // MARK: Vertices and batches

    /// A rounded rectangle or shadow.
    ///
    /// The quad is `rect` grown by `quadOutset` and one device pixel, so the shader's anti-aliased edge has fragments
    /// on its outer side.
    private func appendShape(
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

    private func appendQuad(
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
    private static func corners(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
    }

    /// Two triangles over four corners in the order of `corners(of:)`.
    private func appendTriangles(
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

    private func appendVertex(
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
    private func extendBatch(vertexCount: Int, texture: GPUTexture?, filter: GPUSamplerFilter) {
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

    // MARK: Pixel snapping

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

extension UIColor {
    /// Red, green, blue and alpha, 0...1, not premultiplied.
    var straightColor: SIMD4<Float> {
        SIMD4(
            redValue.toNormalisedFloat(),
            greenValue.toNormalisedFloat(),
            blueValue.toNormalisedFloat(),
            alphaValue.toNormalisedFloat()
        )
    }
}

/// A rectangle of the target in pixels, with the edges between pixels at whole numbers.
private struct PixelBounds: Equatable {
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
