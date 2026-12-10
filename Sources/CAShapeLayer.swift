
#if os(macOS)
import Foundation
#endif

public enum CAShapeLayerLineCap: String {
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
        didSet { CALayer.layerTreeIsDirty = true }
    }

    open var lineDashPattern: [NSNumber]? {
        didSet { strokeSegmentsDidChange() }
    }

    open var lineDashPhase: CGFloat = 0 {
        didSet { strokeSegmentsDidChange() }
    }

    /// `.square`, and the ends of dashes, are drawn as `.butt`.
    open var lineCap: CAShapeLayerLineCap = .butt {
        didSet { CALayer.layerTreeIsDirty = true }
    }

    /// The visible stretches of the path's lines after dashing, in the layer's coordinates.
    private var strokeSegments: [(from: CGPoint, to: CGPoint)]?

    private func strokeSegmentsDidChange() {
        strokeSegments = nil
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
        super.init(layer: layer)
    }

    open override func copy() -> Any {
        CAShapeLayer(layer: self)
    }

    override func renderContent(at origin: CGPoint, opacity: Float, renderer: GPURenderer) {
        guard let path else { return }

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
            for subpath in path.subpaths {
                let quads = subpath.strokeQuads(halfWidth: lineWidth / 2, roundCaps: lineCap == .round)
                renderer.quads(quads, offsetBy: origin, color: color)
            }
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

extension CGPath.Subpath {
    /// The stroke as quads in `appendTriangles` corner order. Neighbouring quads share their mitred corners, so a
    /// translucent stroke has no gaps or doubled-up joints; round caps are half-discs past the open ends.
    func strokeQuads(halfWidth: CGFloat, roundCaps: Bool) -> [[CGPoint]] {
        var points: [CGPoint] = []
        for point in self.points where points.last != point { points.append(point) }
        if isClosed, points.count > 2, points.first == points.last { points.removeLast() }
        guard points.count > 1 else { return [] }

        let segmentCount = isClosed ? points.count : points.count - 1
        let normals = (0 ..< segmentCount).map { index in
            let direction = points[(index + 1) % points.count] - points[index]
            return CGPoint(x: -direction.y, y: direction.x) * (1 / direction.magnitude)
        }
        let offsets = points.indices.map { index in
            let incoming = index > 0 ? normals[index - 1] : (isClosed ? normals[segmentCount - 1] : normals[0])
            let outgoing = index < segmentCount ? normals[index] : incoming
            return miter(between: incoming, and: outgoing) * halfWidth
        }

        var quads = (0 ..< segmentCount).map { index in
            let next = (index + 1) % points.count
            return [points[index] + offsets[index], points[next] + offsets[next], points[index] - offsets[index], points[next] - offsets[next]]
        }
        if roundCaps, !isClosed, let firstNormal = normals.first, let lastNormal = normals.last, let lastPoint = points.last {
            quads += halfDisc(at: points[0], normal: firstNormal, outward: CGPoint(x: -firstNormal.y, y: firstNormal.x), radius: halfWidth)
            quads += halfDisc(at: lastPoint, normal: lastNormal, outward: CGPoint(x: lastNormal.y, y: -lastNormal.x), radius: halfWidth)
        }
        return quads
    }

    private func miter(between incoming: CGPoint, and outgoing: CGPoint) -> CGPoint {
        let sum = incoming + outgoing
        guard sum.magnitude > 0.000001 else { return incoming }
        let direction = sum * (1 / sum.magnitude)
        let lengthAlongNormal = direction.x * incoming.x + direction.y * incoming.y
        return direction * min(1 / lengthAlongNormal, 10)
    }

    private func halfDisc(at center: CGPoint, normal: CGPoint, outward: CGPoint, radius: CGFloat) -> [[CGPoint]] {
        let wedgeCount = max(2, Int(clamping: (.pi * radius / UIBezierPath.maximumArcChordLength).rounded(.up)))
        let rim = (0 ... wedgeCount).map { index in
            let angle = CGFloat.pi * CGFloat(index) / CGFloat(wedgeCount)
            return center + (normal * cos(angle) + outward * sin(angle)) * radius
        }
        return zip(rim, rim.dropFirst()).map { [center, $0.0, center, $0.1] }
    }
}
