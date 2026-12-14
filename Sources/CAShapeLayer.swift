
#if os(macOS)
import Foundation
#endif

public enum CAShapeLayerLineCap: String, Sendable {
    case butt, round, square
}

open class CAShapeLayer: CALayer {
    open var path: CGPath? {
        didSet { strokeSegmentsDidChange() }
    }

    open var fillColor: CGColor? = .black {
        didSet { CALayer.layerTreeIsDirty = true }
    }

    open var strokeColor: CGColor? {
        didSet { CALayer.layerTreeIsDirty = true }
    }

    open var lineWidth: CGFloat = 1 {
        didSet { strokeSegmentsDidChange() }
    }

    open var lineDashPattern: [NSNumber]? {
        didSet { strokeSegmentsDidChange() }
    }

    open var lineDashPhase: CGFloat = 0 {
        didSet { strokeSegmentsDidChange() }
    }

    /// The ends of dashes are drawn as `.butt`.
    open var lineCap: CAShapeLayerLineCap = .butt {
        didSet { strokeSegmentsDidChange() }
    }

    /// The visible stretches of the path's lines after dashing, in the layer's coordinates.
    private var strokeSegments: [(from: CGPoint, to: CGPoint)]?
    /// The undashed stroke, in the layer's coordinates.
    private var strokeQuads: [StrokeQuad]?

    private func strokeSegmentsDidChange() {
        strokeSegments = nil
        strokeQuads = nil
        CALayer.layerTreeIsDirty = true
    }

    public required init() {
        super.init()
    }

    public required init(layer: Any) {
        guard let layer = layer as? CAShapeLayer else { fatalError() }
        path = layer.path
        fillColor = layer.fillColor
        strokeColor = layer.strokeColor
        lineWidth = layer.lineWidth
        lineDashPattern = layer.lineDashPattern
        lineDashPhase = layer.lineDashPhase
        lineCap = layer.lineCap
        strokeSegments = layer.strokeSegments
        strokeQuads = layer.strokeQuads
        super.init(layer: layer)
    }

    open override func copy() -> Any {
        CAShapeLayer(layer: self)
    }

    override func renderContent(at origin: CGPoint, opacity: Float, renderer: GPURenderer) {
        guard let path else { return }

        if path.isEmpty {
            return
        }

        if path.subpaths.isEmpty {
            let rect = path.boundingBox.offsetBy(origin)
            if let fillColor {
                renderer.fill(
                    rect,
                    with: fillColor.multiplyingAlpha(by: opacity),
                    cornerRadius: path.cornerRadius,
                    maskedCorners: .all
                )
            }

            if let strokeColor, lineWidth > 0 {
                renderer.outline(
                    rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2),
                    lineColor: strokeColor.multiplyingAlpha(by: opacity),
                    lineThickness: lineWidth,
                    cornerRadius: path.cornerRadius + lineWidth / 2,
                    maskedCorners: .all
                )
            }
            return
        }

        guard let strokeColor, lineWidth > 0 else { return }
        let color = strokeColor.multiplyingAlpha(by: opacity)
        if (lineDashPattern ?? []).isEmpty {
            let halfWidth = lineWidth / 2
            let quads = strokeQuads ?? path.subpaths.flatMap { $0.strokeQuads(halfWidth: halfWidth, lineCap: lineCap) }
            strokeQuads = quads
            renderer.quads(quads, offsetBy: origin, color: color)
            return
        }

        let segments = strokeSegments ?? dashedSegments(of: path)
        strokeSegments = segments
        renderer.lines(segments, offsetBy: origin, color: color, lineThickness: lineWidth)
    }

    private func dashedSegments(of path: CGPath) -> [(from: CGPoint, to: CGPoint)] {
        let pattern = (lineDashPattern ?? []).map { CGFloat($0.doubleValue) }.filter { $0 >= 0 }
        var segments: [(from: CGPoint, to: CGPoint)] = []
        for subpath in path.subpaths {
            var points = subpath.points
            if subpath.isClosed, let first = points.first { points.append(first) }
            var dash = DashState(pattern: pattern, phase: lineDashPhase)
            for (start, end) in zip(points, points.dropFirst()) {
                dash.stroke(from: start, to: end) { segments.append(($0, $1)) }
            }
        }
        return segments
    }
}

private struct DashState {
    let pattern: [CGFloat]
    var index = 0
    var remainingInDash: CGFloat
    var isOn: Bool { index % 2 == 0 }

    init(pattern: [CGFloat], phase: CGFloat) {
        self.pattern = pattern.reduce(0, +) > 0 ? pattern : []
        remainingInDash = self.pattern.first ?? .infinity
        var phase = phase
        while !self.pattern.isEmpty, phase > 0 {
            let step = min(phase, remainingInDash)
            phase -= step
            remainingInDash -= step
            if remainingInDash <= 0 { advance() }
        }
    }

    mutating func advance() {
        index = (index + 1) % pattern.count
        remainingInDash = pattern[index]
    }

    mutating func stroke(from start: CGPoint, to end: CGPoint, draw: (CGPoint, CGPoint) -> Void) {
        let length = (end - start).magnitude
        guard length > 0 else { return }
        var travelled: CGFloat = 0
        while travelled < length {
            let step = min(remainingInDash, length - travelled)
            if isOn {
                draw(start + (end - start) * (travelled / length), start + (end - start) * ((travelled + step) / length))
            }
            travelled += step
            remainingInDash -= step
            if remainingInDash <= 0 { advance() }
        }
    }
}

/// Four corners, in the order `GPURenderer.appendTriangles` draws as two triangles.
struct StrokeQuad {
    let topLeft, topRight, bottomLeft, bottomRight: CGPoint
}

extension CGPath.Subpath {
    /// The stroke as quads, with caps past the open ends.
    ///
    /// Neighboring quads share their mitered corners, so a translucent stroke has no gaps or doubled-up joints. Past
    /// the miter limit, both segments end flat, overlapping on the inner side, and a triangle bevels the outer side.
    func strokeQuads(halfWidth: CGFloat, lineCap: CAShapeLayerLineCap) -> [StrokeQuad] {
        let points = deduplicatedPoints
        guard points.count > 1 else {
            return []
        }

        let segmentCount = isClosed ? points.count : points.count - 1
        let normals = (0 ..< segmentCount).map { index in
            let direction = points[(index + 1) % points.count] - points[index]
            return CGPoint(x: -direction.y, y: direction.x) * (1 / direction.magnitude)
        }

        let joinIndices = isClosed ? 0 ..< points.count : 1 ..< segmentCount
        let miters = points.indices.map { index -> CGPoint? in
            guard joinIndices.contains(index) else {
                return nil
            }

            return miter(between: normals[(index + segmentCount - 1) % segmentCount], and: normals[index])
        }

        let sides = (0 ..< segmentCount).map { index in
            let next = (index + 1) % points.count
            let startOffset = (miters[index] ?? normals[index]) * halfWidth
            let endOffset = (miters[next] ?? normals[index]) * halfWidth
            return StrokeQuad(
                topLeft: points[index] + startOffset,
                topRight: points[next] + endOffset,
                bottomLeft: points[index] - startOffset,
                bottomRight: points[next] - endOffset
            )
        }

        let bevels = joinIndices.lazy.filter { miters[$0] == nil }.map { index in
            bevel(
                at: points[index],
                incoming: normals[(index + segmentCount - 1) % segmentCount],
                outgoing: normals[index],
                halfWidth: halfWidth
            )
        }

        if isClosed {
            return sides + bevels
        }

        let firstNormal = normals[0]
        let lastNormal = normals[segmentCount - 1]
        let startCap = cap(
            lineCap,
            at: points[0],
            offset: firstNormal * halfWidth,
            outward: CGPoint(x: -firstNormal.y, y: firstNormal.x) * halfWidth
        )

        let endCap = cap(
            lineCap,
            at: points[segmentCount],
            offset: lastNormal * halfWidth,
            outward: CGPoint(x: lastNormal.y, y: -lastNormal.x) * halfWidth
        )

        return sides + bevels + startCap + endCap
    }

    private var deduplicatedPoints: [CGPoint] {
        let changes = zip(points, points.dropFirst()).compactMap { $0 == $1 ? nil : $1 }
        let withoutRepeats = Array(points.prefix(1)) + changes
        guard isClosed, withoutRepeats.count > 2, withoutRepeats.first == withoutRepeats.last else {
            return withoutRepeats
        }

        return Array(withoutRepeats.dropLast())
    }

    /// Core Animation's default `miterLimit`, which these strokes keep fixed.
    private static let miterLimit: CGFloat = 10

    private func miter(between incoming: CGPoint, and outgoing: CGPoint) -> CGPoint? {
        let sum = incoming + outgoing
        // The unit normals' sum is 2 cos(turn / 2) long, and the miter 1 / cos(turn / 2) line widths.
        let miterLength = 2 / sum.magnitude
        guard miterLength <= Self.miterLimit else {
            return nil
        }

        return sum * (miterLength / sum.magnitude)
    }

    private func bevel(at point: CGPoint, incoming: CGPoint, outgoing: CGPoint, halfWidth: CGFloat) -> StrokeQuad {
        let outerSide = incoming.x * outgoing.y - incoming.y * outgoing.x < 0 ? halfWidth : -halfWidth
        return StrokeQuad(
            topLeft: point,
            topRight: point + incoming * outerSide,
            bottomLeft: point,
            bottomRight: point + outgoing * outerSide
        )
    }

    /// The quads past an open end. `offset` reaches from `end` to the stroke's edge, and `outward` as far past the end.
    private func cap(
        _ lineCap: CAShapeLayerLineCap,
        at end: CGPoint,
        offset: CGPoint,
        outward: CGPoint
    ) -> [StrokeQuad] {
        switch lineCap {
        case .butt: return []

        case .square:
            return [
                StrokeQuad(
                    topLeft: end + offset,
                    topRight: end + offset + outward,
                    bottomLeft: end - offset,
                    bottomRight: end - offset + outward
                ),
            ]

        case .round:
            let wedgeCount = max(2, UIBezierPath.chordCount(sweep: .pi, radius: outward.magnitude))
            let rim = (0 ... wedgeCount).map { index in
                let angle = CGFloat.pi * CGFloat(index) / CGFloat(wedgeCount)
                return end + offset * cos(angle) + outward * sin(angle)
            }

            return zip(rim, rim.dropFirst()).map {
                StrokeQuad(topLeft: end, topRight: $0, bottomLeft: end, bottomRight: $1)
            }
        }
    }
}
