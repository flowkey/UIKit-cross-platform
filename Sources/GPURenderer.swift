/// Records what the layer tree draws in a frame (`GPUFrame`) and hands it to the GPU device. Positions go through the current
/// `transform` (layer coordinates to the target's points) and an orthographic projection onto the target; shapes and masks are
/// evaluated in layer coordinates by the shader.
@MainActor
final class GPURenderer {
    let device: GPUDevice

    /// Layer coordinates to the target's points.
    var transform = CATransform3DIdentity
    /// In the target's points; nil draws everywhere.
    var clippingRect: CGRect?
    /// The image whose alpha multiplies what is drawn, and its frame in layer coordinates.
    var mask: (image: CGImage, frame: CGRect)?

    private var frame = GPUFrame()
    /// The pass being recorded last, and those it interrupted.
    private var passes: [PassRecording] = []
    /// Offscreen textures for group opacity, reused across frames; each group in a frame gets its own.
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

    /// Starts a frame into the screen, which shows `pointSize` points. False while the device has no screen to draw into.
    func beginFrame(pointSize: CGSize) -> Bool {
        guard let pixels = device.screenPixelSize, pointSize.width > 0, pointSize.height > 0 else { return false }
        frame = GPUFrame()
        groupTexturesInUse = 0
        transform = CATransform3DIdentity
        clippingRect = nil
        mask = nil
        passes = [PassRecording(
            pass: GPUPass(target: nil), pointSize: pointSize,
            pixelsPerPoint: (CGFloat(pixels.width) / pointSize.width, CGFloat(pixels.height) / pointSize.height),
            savedTransform: transform, savedClippingRect: nil, savedMask: nil)]
        return true
    }

    /// Draws the recorded frame. False when the screen could not be drawn.
    func endFrame() -> Bool {
        guard let screen = passes.popLast() else { return false }
        frame.passes.append(screen.pass)
        collapseQuadsCoveredByLaterOpaqueRectangles(in: screen)
        defer { frame = GPUFrame() }
        return device.draw(frame)
    }

    // MARK: Occlusion

    /// Collapses each quad of `recording` that an opaque solid rectangle drawn after it covers entirely, and cuts a solid rectangle
    /// back to what those leave uncovered, so the GPU doesn't fill pixels that are painted over anyway: filling pixels is most of a
    /// frame's work on slow phones.
    private func collapseQuadsCoveredByLaterOpaqueRectangles(in recording: PassRecording) {
        let width = Float(recording.pointSize.width * recording.pixelsPerPoint.x)
        let height = Float(recording.pointSize.height * recording.pixelsPerPoint.y)
        var covers: [PixelBounds] = []
        for batch in recording.pass.batches.reversed() {
            let scissor = batch.scissor.map {
                PixelBounds(minX: Float($0.x), minY: Float($0.y), maxX: Float($0.x + $0.width), maxY: Float($0.y + $0.height))
            }
            for first in stride(from: batch.firstVertex + batch.vertexCount - 6, through: batch.firstVertex, by: -6) {
                guard var drawn = pixelBounds(ofQuadAt: first, width: width, height: height) else { continue }
                if let scissor { drawn = drawn.intersection(scissor) }
                if covers.contains(where: { $0.contains(drawn.outward) }) {
                    for index in first ..< first + 6 { frame.vertices[index].position = SIMD4(0, 0, 0, 1) }
                    continue
                }
                guard isSolidRectangle(at: first) else { continue }
                let whole = drawn.outward, trimmed = whole.trimmed(by: covers)
                if trimmed.isEmpty {
                    for index in first ..< first + 6 { frame.vertices[index].position = SIMD4(0, 0, 0, 1) }
                    continue
                }
                // Only the edges a cover moved change; the others stay where they were drawn.
                let visible = PixelBounds(
                    minX: trimmed.minX != whole.minX ? trimmed.minX : drawn.minX, minY: trimmed.minY != whole.minY ? trimmed.minY : drawn.minY,
                    maxX: trimmed.maxX != whole.maxX ? trimmed.maxX : drawn.maxX, maxY: trimmed.maxY != whole.maxY ? trimmed.maxY : drawn.maxY)
                if visible.minX != drawn.minX || visible.minY != drawn.minY || visible.maxX != drawn.maxX || visible.maxY != drawn.maxY {
                    setQuad(at: first, to: visible, width: width, height: height)
                    drawn = visible
                }
                if frame.vertices[first].colour.w >= 1, !drawn.inward.isEmpty { covers.append(drawn.inward) }
            }
        }
    }

    /// The quad's extent in the target's pixels; nil when a vertex is behind the viewer.
    private func pixelBounds(ofQuadAt first: Int, width: Float, height: Float) -> PixelBounds? {
        var bounds = PixelBounds(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for vertex in frame.vertices[first ..< first + 6] {
            let position = vertex.position
            guard position.w > 0 else { return nil }
            // Clip space (y up) to pixels, top row first.
            let x = (position.x / position.w + 1) / 2 * width, y = (1 - position.y / position.w) / 2 * height
            bounds = PixelBounds(minX: min(bounds.minX, x), minY: min(bounds.minY, y), maxX: max(bounds.maxX, x), maxY: max(bounds.maxY, y))
        }
        return bounds
    }

    /// Moves the quad's corners onto `bounds`, in pixels.
    private func setQuad(at first: Int, to bounds: PixelBounds, width: Float, height: Float) {
        let left = bounds.minX / width * 2 - 1, right = bounds.maxX / width * 2 - 1
        let top = 1 - bounds.minY / height * 2, bottom = 1 - bounds.maxY / height * 2
        for (index, corner) in [(left, top), (right, top), (left, bottom), (left, bottom), (right, top), (right, bottom)].enumerated() {
            frame.vertices[first + index].position = SIMD4(corner.0, corner.1, 0, 1)
        }
    }

    /// An unmasked solid fill whose corners (in `appendTriangles`' order) line up with the axes.
    private func isSolidRectangle(at first: Int) -> Bool {
        let quad = frame.vertices[first ..< first + 6]
        guard quad.allSatisfy({ Int($0.shape.w) == GPUDrawMode.solid.rawValue && $0.position.w == 1 }) else { return false }
        let topLeft = quad[first].position, topRight = quad[first + 1].position
        let bottomLeft = quad[first + 2].position, bottomRight = quad[first + 5].position
        return topLeft.y == topRight.y && bottomLeft.y == bottomRight.y && topLeft.x == bottomLeft.x && topRight.x == bottomRight.x
    }

    // MARK: Offscreen passes

    /// Draws into an offscreen copy of the screen until `endOffscreenGroup` composites it once, as Core Animation does for group
    /// opacity (overlapping translucent sublayers don't show through each other), rounded-corner clipping and masks.
    func beginOffscreenGroup() -> Bool {
        guard let screenPixels = device.screenPixelSize, let texture = groupTexture(width: screenPixels.width, height: screenPixels.height)
        else { return false }
        let screen = current
        passes.append(PassRecording(
            pass: GPUPass(target: texture), pointSize: screen.pointSize, pixelsPerPoint: screen.pixelsPerPoint,
            savedTransform: transform, savedClippingRect: clippingRect, savedMask: mask, firstVertex: frame.vertices.count))
        return true
    }

    /// Composites the group over the part of the screen it drew into: only that part is cleared, drawn and blended. With a
    /// `clip`, only where the clip lets it through.
    func endOffscreenGroup(opacity: Float, clip: GPUGroupClip? = nil) {
        guard passes.count > 1, var group = passes.popLast(), let texture = group.pass.target else { return }
        transform = group.savedTransform
        clippingRect = group.savedClippingRect
        mask = group.savedMask
        defer {
            transform = group.savedTransform
            clippingRect = group.savedClippingRect
            mask = group.savedMask
        }
        guard let drawnPixels = pixelsCovered(byVerticesFrom: group.firstVertex, in: group) else { return }
        group.pass.area = drawnPixels
        frame.passes.append(group.pass)
        let pixels = group.pixelsPerPoint
        let drawnRect = CGRect(
            x: CGFloat(drawnPixels.x) / pixels.x, y: CGFloat(drawnPixels.y) / pixels.y,
            width: CGFloat(drawnPixels.width) / pixels.x, height: CGFloat(drawnPixels.height) / pixels.y)

        guard let clip else {
            transform = CATransform3DIdentity
            mask = nil
            let size = group.pointSize
            appendQuad(
                drawnRect,
                textureRect: CGRect(x: drawnRect.minX / size.width, y: drawnRect.minY / size.height,
                                    width: drawnRect.width / size.width, height: drawnRect.height / size.height),
                colour: SIMD4(1, 1, 1, opacity), mode: [.textured, .premultipliedTexture], texture: texture, filter: .linear)
            return
        }

        // The clip is drawn in the layer's coordinates and samples the group where each fragment lands on the target, so it
        // follows any transform. The scissor keeps it to the pixels the group drew.
        let visibleRect = clippingRect?.intersection(drawnRect) ?? drawnRect
        guard !visibleRect.isNull, !visibleRect.isEmpty, !clip.rect.isNull, !clip.rect.isEmpty else { return }
        clippingRect = visibleRect
        mask = clip.mask
        var mode: GPUDrawMode = [.textured, .premultipliedTexture, .sampledAtTargetPixel]
        if clip.cornerRadius > 0 { mode.insert(.roundedClip) }
        if mask != nil { mode.insert(.masked) }
        let rounded = clip.roundedRect
        let onePixel = CGPoint(x: 1 / CGFloat(texture.width), y: 1 / CGFloat(texture.height))
        appendTriangles(
            corners: Self.corners(of: clip.rect), textureCorners: Array(repeating: onePixel, count: 4), colour: SIMD4(1, 1, 1, opacity),
            shapeRect: SIMD4(Float(rounded.minX), Float(rounded.minY), Float(rounded.width), Float(rounded.height)),
            shape: SIMD4(Float(clip.cornerRadius), 0, Float(clip.maskedCorners.rawValue), Float(mode.rawValue)),
            texture: texture, filter: .linear)
    }

    /// The whole target pixels the vertices from `firstVertex` on reach, nil when none. A vertex behind the viewer projects
    /// anywhere, so it counts as the whole target.
    private func pixelsCovered(byVerticesFrom firstVertex: Int, in recording: PassRecording) -> GPUPixelRect? {
        let targetWidth = Float((recording.pointSize.width * recording.pixelsPerPoint.x).rounded())
        let targetHeight = Float((recording.pointSize.height * recording.pixelsPerPoint.y).rounded())
        var minimum = SIMD2<Float>(repeating: .infinity), maximum = SIMD2<Float>(repeating: -.infinity)
        for vertex in frame.vertices[firstVertex...] {
            let position = vertex.position
            guard position.w > 0 else { return GPUPixelRect(x: 0, y: 0, width: Int(targetWidth), height: Int(targetHeight)) }
            // Clip space (y up) to the unit square, top row first.
            let point = SIMD2((position.x / position.w + 1) / 2, (1 - position.y / position.w) / 2)
            minimum = pointwiseMin(minimum, point)
            maximum = pointwiseMax(maximum, point)
        }
        // Edges within a hundredth of a pixel of a pixel boundary are on it: clip space doesn't round-trip exactly.
        let tolerance: Float = 0.01
        let left = max(0, (minimum.x * targetWidth + tolerance).rounded(.down))
        let top = max(0, (minimum.y * targetHeight + tolerance).rounded(.down))
        let right = min(targetWidth, (maximum.x * targetWidth - tolerance).rounded(.up))
        let bottom = min(targetHeight, (maximum.y * targetHeight - tolerance).rounded(.up))
        guard right > left, bottom > top else { return nil }
        return GPUPixelRect(x: Int(left), y: Int(top), width: Int(right - left), height: Int(bottom - top))
    }

    /// Frees the group opacity textures, which the next group makes again: nothing draws while the app is in the background.
    func freeOffscreenTextures() {
        groupTextures.removeAll()
        device.freeReleasedResources()
    }

    private func groupTexture(width: Int, height: Int) -> GPUTexture? {
        defer { groupTexturesInUse += 1 }
        if groupTexturesInUse < groupTextures.count {
            let existing = groupTextures[groupTexturesInUse]
            if existing.width == width, existing.height == height { return existing }
        }
        guard let texture = device.makeTexture(
            width: width, height: height, format: .rgba8, mipmapped: false, isRenderTarget: true, pixels: nil, bytesPerRow: 0)
        else { return nil }
        if groupTexturesInUse < groupTextures.count {
            groupTextures[groupTexturesInUse] = texture
        } else {
            groupTextures.append(texture)
        }
        return texture
    }

    /// Draws `body` into `image` (made with `CGImage(width:height:)`), cleared first, in the image's pixels with no transform, clip
    /// or mask. The pass runs before the frame's screen pass. Used to (re)build a layer's cached `contents`.
    func drawIntoTexture(_ image: CGImage, _ body: () -> Void) {
        guard let texture = image.texture, !passes.isEmpty else { return }
        passes.append(PassRecording(
            pass: GPUPass(target: texture), pointSize: CGSize(width: image.width, height: image.height), pixelsPerPoint: (1, 1),
            savedTransform: transform, savedClippingRect: clippingRect, savedMask: mask))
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

    func fill(_ rect: CGRect, with colour: UIColor, cornerRadius: CGFloat, maskedCorners: CACornerMask = .all) {
        if cornerRadius >= 1 {
            let snapped = pixelSnapped(rect)
            // Any border at least half the smaller side leaves no hole: a solid fill.
            appendShape(snapped, mode: .roundedRect, colour: colour.straightColour, cornerRadius: cornerRadius,
                        edgeWidth: max(snapped.width, snapped.height), maskedCorners: maskedCorners)
        } else {
            appendQuad(rect, textureRect: .zero, colour: colour.straightColour, mode: .solid, texture: nil, filter: .linear)
        }
    }

    /// The border drawn inside `rect`, as CSS and iOS borders are.
    func outline(_ rect: CGRect, lineColour: UIColor, lineThickness: CGFloat, cornerRadius: CGFloat, maskedCorners: CACornerMask = .all) {
        appendShape(pixelSnapped(rect), mode: .roundedRect, colour: lineColour.straightColour, cornerRadius: max(cornerRadius, 0),
                    edgeWidth: lineThickness, maskedCorners: maskedCorners)
    }

    /// A feathered drop shadow: opaque inside `shapeRect`, fading to zero over `blurRadius` outside it (and up over the same
    /// distance inside).
    func shadow(_ shapeRect: CGRect, colour: UIColor, cornerRadius: CGFloat, maskedCorners: CACornerMask = .all, blurRadius: CGFloat) {
        appendShape(shapeRect, mode: .shadow, colour: colour.straightColour, cornerRadius: cornerRadius, edgeWidth: blurRadius,
                    maskedCorners: maskedCorners, quadOutset: blurRadius)
    }

    func lines(_ segments: [(from: CGPoint, to: CGPoint)], offsetBy offset: CGPoint, colour: UIColor, lineThickness: CGFloat) {
        let colour = colour.straightColour
        let halfThickness = lineThickness / 2
        for segment in segments {
            let from = segment.from + offset, to = segment.to + offset
            let length = ((to.x - from.x) * (to.x - from.x) + (to.y - from.y) * (to.y - from.y)).squareRoot()
            guard length > 0 else { continue }
            let normal = CGPoint(x: -(to.y - from.y) / length * halfThickness, y: (to.x - from.x) / length * halfThickness)
            let corners = [from + normal, to + normal, from - normal, to - normal]
            appendTriangles(corners: corners, textureCorners: nil, colour: colour, shapeRect: .zero, shape: SIMD4(0, 0, 0, 0),
                            texture: nil, filter: .linear)
        }
    }

    /// Draws `image` over `rect` (layer coordinates), the part of the image in `textureRect` (0...1 on both axes). With
    /// `snapsToPixels`, an untransformed or only translated and scaled quad lands on whole device pixels, keeping text crisp.
    func blit(_ image: CGImage, in rect: CGRect, textureRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), opacity: Float,
              snapsToPixels: Bool = true) {
        guard let texture = image.texture else { return }
        blit(texture, isPremultiplied: image.isPremultiplied, filter: image.samplerFilter, in: rect, textureRect: textureRect,
             opacity: opacity, snapsToPixels: snapsToPixels)
    }

    func blit(
        _ texture: GPUTexture, isPremultiplied: Bool, filter: GPUSamplerFilter, in rect: CGRect,
        textureRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), opacity: Float, snapsToPixels: Bool = true
    ) {
        var mode: GPUDrawMode = .textured
        if isPremultiplied { mode.insert(.premultipliedTexture) }
        appendQuad(snapsToPixels ? pixelSnapped(rect) : rect, textureRect: textureRect, colour: SIMD4(1, 1, 1, opacity),
                   mode: mode, texture: texture, filter: filter)
    }

    /// A linear gradient over `rect` as Core Animation draws it: `startPoint` and `endPoint` in the unit square of `rect`, each
    /// stop's colour at its location, interpolated between them and constant beyond the first and last.
    func fillGradient(_ rect: CGRect, startPoint: CGPoint, endPoint: CGPoint, colours: [SIMD4<Float>], locations: [Float]) {
        guard let firstColour = colours.first, rect.width > 0, rect.height > 0 else { return }
        let direction = CGPoint(x: endPoint.x - startPoint.x, y: endPoint.y - startPoint.y)
        let lengthSquared = direction.x * direction.x + direction.y * direction.y
        let unitSquare = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        func position(of point: CGPoint) -> CGFloat {
            lengthSquared > 0.00001 ? ((point.x - startPoint.x) * direction.x + (point.y - startPoint.y) * direction.y) / lengthSquared : 0
        }
        func colour(at position: CGFloat) -> SIMD4<Float> {
            let position = Float(min(max(position, 0), 1))
            var result = firstColour
            for stop in 0 ..< min(colours.count, locations.count) - 1 where position >= locations[stop] {
                let span = max(locations[stop + 1] - locations[stop], 0.000001)
                let fraction = min(max((position - locations[stop]) / span, 0), 1)
                result = colours[stop] + (colours[stop + 1] - colours[stop]) * fraction
            }
            return result
        }
        // Between consecutive stop positions the colour is linear in the position, which is linear on the rect: one polygon per band
        // with its corners' colours draws the gradient exactly.
        var boundaries = locations.prefix(colours.count).map { CGFloat($0) }
        boundaries.insert(-.greatestFiniteMagnitude, at: 0)
        boundaries.append(.greatestFiniteMagnitude)
        for band in 0 ..< boundaries.count - 1 {
            var polygon = unitSquare
            polygon = Self.clip(polygon, keeping: { position(of: $0) - boundaries[band] })
            polygon = Self.clip(polygon, keeping: { boundaries[band + 1] - position(of: $0) })
            guard polygon.count >= 3 else { continue }
            let points = polygon.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
            let pointColours = polygon.map { colour(at: position(of: $0)) }
            for corner in 1 ..< points.count - 1 {
                for index in [0, corner, corner + 1] {
                    appendVertex(points[index], textureCoordinate: .zero, colour: pointColours[index], shapeRect: .zero, shape: .zero)
                }
                extendBatch(vertexCount: 3, texture: nil, filter: .linear)
            }
        }
    }

    /// The part of the convex `polygon` where `distance` is at least zero (Sutherland-Hodgman against one line).
    private static func clip(_ polygon: [CGPoint], keeping distance: (CGPoint) -> CGFloat) -> [CGPoint] {
        var result: [CGPoint] = []
        for index in polygon.indices {
            let point = polygon[index], next = polygon[(index + 1) % polygon.count]
            let pointDistance = distance(point), nextDistance = distance(next)
            if pointDistance >= 0 { result.append(point) }
            if (pointDistance >= 0) != (nextDistance >= 0) {
                let fraction = pointDistance / (pointDistance - nextDistance)
                result.append(CGPoint(x: point.x + (next.x - point.x) * fraction, y: point.y + (next.y - point.y) * fraction))
            }
        }
        return result
    }

    // MARK: Vertices and batches

    /// A rounded rectangle or shadow: the quad around `rect` grown by `quadOutset` and one device pixel, so the shader's
    /// anti-aliased edge has fragments on its outer side.
    private func appendShape(
        _ rect: CGRect, mode: GPUDrawMode, colour: SIMD4<Float>, cornerRadius: CGFloat, edgeWidth: CGFloat,
        maskedCorners: CACornerMask, quadOutset: CGFloat = 0
    ) {
        let pixels = current.pixelsPerPoint
        let quad = rect.insetBy(dx: -quadOutset - 1 / pixels.x, dy: -quadOutset - 1 / pixels.y)
        let shapeRect = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))
        var drawMode = mode
        if mask != nil { drawMode.insert(.masked) }
        let shape = SIMD4(Float(cornerRadius), Float(edgeWidth), Float(maskedCorners.rawValue), Float(drawMode.rawValue))
        appendTriangles(corners: Self.corners(of: quad), textureCorners: nil, colour: colour, shapeRect: shapeRect, shape: shape,
                        texture: nil, filter: .linear)
    }

    private func appendQuad(
        _ rect: CGRect, textureRect: CGRect, colour: SIMD4<Float>, mode: GPUDrawMode, texture: GPUTexture?, filter: GPUSamplerFilter
    ) {
        var drawMode = mode
        if mask != nil { drawMode.insert(.masked) }
        appendTriangles(
            corners: Self.corners(of: rect), textureCorners: Self.corners(of: textureRect), colour: colour, shapeRect: .zero,
            shape: SIMD4(0, 0, 0, Float(drawMode.rawValue)), texture: texture, filter: filter)
    }

    /// Top left, top right, bottom left, bottom right.
    private static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    /// Two triangles over four corners in the order of `corners(of:)`.
    private func appendTriangles(
        corners: [CGPoint], textureCorners: [CGPoint]?, colour: SIMD4<Float>, shapeRect: SIMD4<Float>, shape: SIMD4<Float>,
        texture: GPUTexture?, filter: GPUSamplerFilter
    ) {
        for index in [0, 1, 2, 2, 1, 3] {
            appendVertex(corners[index], textureCoordinate: textureCorners?[index] ?? .zero, colour: colour, shapeRect: shapeRect,
                         shape: shape)
        }
        extendBatch(vertexCount: 6, texture: texture, filter: filter)
    }

    private func appendVertex(_ point: CGPoint, textureCoordinate: CGPoint, colour: SIMD4<Float>, shapeRect: SIMD4<Float>, shape: SIMD4<Float>) {
        let x = Float(point.x), y = Float(point.y), t = transform
        let transformedX = t.m11 * x + t.m21 * y + t.m41
        let transformedY = t.m12 * x + t.m22 * y + t.m42
        let transformedW = t.m14 * x + t.m24 * y + t.m44
        let size = current.pointSize
        // Points to clip space, y up; the backends map clip space onto their targets top row first.
        let position = SIMD4(
            transformedX * 2 / Float(size.width) - transformedW, transformedW - transformedY * 2 / Float(size.height), 0, transformedW)
        let maskRect = mask.map { SIMD4(Float($0.frame.minX), Float($0.frame.minY), Float($0.frame.width), Float($0.frame.height)) }
        frame.vertices.append(GPUVertex(
            position: position, localAndTexture: SIMD4(x, y, Float(textureCoordinate.x), Float(textureCoordinate.y)),
            colour: colour, shapeRect: shapeRect, shape: shape, maskRect: maskRect ?? .zero))
    }

    /// Adds the last `vertexCount` vertices to the current batch, or starts a new one when the textures, sampler or scissor differ.
    private func extendBatch(vertexCount: Int, texture: GPUTexture?, filter: GPUSamplerFilter) {
        let maskTexture = mask?.image.texture
        let scissor = clippingRect.map { scissorRect(for: $0) }
        let first = frame.vertices.count - vertexCount
        if var last = current.pass.batches.last, last.texture === texture, last.mask === maskTexture, last.filter == filter,
           last.scissor == scissor, last.firstVertex + last.vertexCount == first {
            last.vertexCount += vertexCount
            current.pass.batches[current.pass.batches.count - 1] = last
        } else {
            current.pass.batches.append(GPUBatch(
                texture: texture, mask: maskTexture, filter: filter, scissor: scissor, firstVertex: first, vertexCount: vertexCount))
        }
    }

    private func scissorRect(for rect: CGRect) -> GPUPixelRect {
        let pixels = current.pixelsPerPoint
        let minX = max(0, (rect.minX * pixels.x).rounded()), minY = max(0, (rect.minY * pixels.y).rounded())
        let maxX = max(minX, (rect.maxX * pixels.x).rounded()), maxY = max(minY, (rect.maxY * pixels.y).rounded())
        return GPUPixelRect(x: Int(minX), y: Int(minY), width: Int(maxX - minX), height: Int(maxY - minY))
    }

    // MARK: Pixel snapping

    /// `rect` with its edges on the target's pixel grid, when `transform` only translates and scales; unchanged otherwise.
    /// Snapping in screen space, with the current translation folded in, keeps abutting shapes on the same line wherever they sit.
    func pixelSnapped(_ rect: CGRect) -> CGRect {
        let t = transform
        guard t.m12 == 0, t.m21 == 0, t.m14 == 0, t.m24 == 0, t.m44 == 1, t.m11 != 0, t.m22 != 0 else { return rect }
        let pixels = current.pixelsPerPoint
        func snap(_ value: CGFloat, scale: Float, translation: Float, pixelsPerPoint: CGFloat) -> CGFloat {
            let onScreen = value * CGFloat(scale) + CGFloat(translation)
            return ((onScreen * pixelsPerPoint).rounded() / pixelsPerPoint - CGFloat(translation)) / CGFloat(scale)
        }
        let left = snap(rect.minX, scale: t.m11, translation: t.m41, pixelsPerPoint: pixels.x)
        let right = snap(rect.maxX, scale: t.m11, translation: t.m41, pixelsPerPoint: pixels.x)
        let top = snap(rect.minY, scale: t.m22, translation: t.m42, pixelsPerPoint: pixels.y)
        let bottom = snap(rect.maxY, scale: t.m22, translation: t.m42, pixelsPerPoint: pixels.y)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

extension UIColor {
    /// Red, green, blue and alpha, 0...1, not premultiplied.
    var straightColour: SIMD4<Float> {
        SIMD4(redValue.toNormalisedFloat(), greenValue.toNormalisedFloat(), blueValue.toNormalisedFloat(), alphaValue.toNormalisedFloat())
    }
}

/// A rectangle of the target in pixels, edges between pixels at whole numbers.
private struct PixelBounds {
    var minX: Float
    var minY: Float
    var maxX: Float
    var maxY: Float

    var isEmpty: Bool { maxX <= minX || maxY <= minY }
    /// Edges within this many pixels of a pixel boundary are on it: clip space doesn't round-trip exactly.
    private static let tolerance: Float = 0.01

    /// The whole pixels any part of it touches.
    var outward: PixelBounds {
        let tolerance = Self.tolerance
        return PixelBounds(
            minX: (minX + tolerance).rounded(.down), minY: (minY + tolerance).rounded(.down),
            maxX: (maxX - tolerance).rounded(.up), maxY: (maxY - tolerance).rounded(.up))
    }

    /// The whole pixels it covers completely.
    var inward: PixelBounds {
        let tolerance = Self.tolerance
        return PixelBounds(
            minX: (minX - tolerance).rounded(.up), minY: (minY - tolerance).rounded(.up),
            maxX: (maxX + tolerance).rounded(.down), maxY: (maxY + tolerance).rounded(.down))
    }

    func intersection(_ other: PixelBounds) -> PixelBounds {
        PixelBounds(minX: max(minX, other.minX), minY: max(minY, other.minY), maxX: min(maxX, other.maxX), maxY: min(maxY, other.maxY))
    }

    /// What `covers` leave of it, cut back along one axis wherever a cover spans the other axis and reaches one of its edges.
    func trimmed(by covers: [PixelBounds]) -> PixelBounds {
        var visible = self
        var changed = true
        while changed, !visible.isEmpty {
            changed = false
            for cover in covers {
                let spansX = cover.minX <= visible.minX && cover.maxX >= visible.maxX
                let spansY = cover.minY <= visible.minY && cover.maxY >= visible.maxY
                let before = visible
                if spansX, cover.minY <= visible.minY, cover.maxY > visible.minY { visible.minY = cover.maxY }
                if spansX, cover.maxY >= visible.maxY, cover.minY < visible.maxY { visible.maxY = cover.minY }
                if spansY, cover.minX <= visible.minX, cover.maxX > visible.minX { visible.minX = cover.maxX }
                if spansY, cover.maxX >= visible.maxX, cover.minX < visible.maxX { visible.maxX = cover.minX }
                if visible.minX != before.minX || visible.minY != before.minY || visible.maxX != before.maxX || visible.maxY != before.maxY {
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
