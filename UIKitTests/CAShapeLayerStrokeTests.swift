import GPUCore
import Testing
@testable import UIKit

struct CAShapeLayerStrokeTests {
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    private func triangleArea(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
        abs((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
    }

    private func area(of quads: [StrokeQuad]) -> CGFloat {
        quads.reduce(0) { area, quad in
            let first = triangleArea(quad.topLeft, quad.topRight, quad.bottomLeft)
            let second = triangleArea(quad.bottomLeft, quad.topRight, quad.bottomRight)
            return area + first + second
        }
    }

    private func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, contains point: CGPoint) -> Bool {
        let partAreas = triangleArea(a, b, point) + triangleArea(b, c, point) + triangleArea(c, a, point)
        return abs(partAreas - triangleArea(a, b, c)) < 0.000001
    }

    private func covers(_ quads: [StrokeQuad], _ point: CGPoint) -> Bool {
        quads.contains { quad in
            triangle(quad.topLeft, quad.topRight, quad.bottomLeft, contains: point)
                || triangle(quad.bottomLeft, quad.topRight, quad.bottomRight, contains: point)
        }
    }

    private func corners(of quads: [StrokeQuad]) -> [CGPoint] {
        quads.flatMap { [$0.topLeft, $0.topRight, $0.bottomLeft, $0.bottomRight] }
    }

    private func subpath(_ points: [CGPoint], isClosed: Bool) -> CGPath.Subpath {
        CGPath.Subpath(points: points, isClosed: isClosed)
    }

    private func line(from start: CGPoint, to end: CGPoint) -> CGPath {
        let line = UIBezierPath()
        line.move(to: start)
        line.addLine(to: end)
        return line.cgPath
    }

    @MainActor private func strokeBounds(of layer: CAShapeLayer, drawnBy renderer: GPURenderer) throws -> CGRect {
        try #require(renderer.beginFrame(pointSize: CGSize(width: 100, height: 50)))
        layer.renderContent(at: .zero, opacity: 1, renderer: renderer)
        let positions = renderer.frame.vertices.map { $0.localAndTexture }
        return CGRect(boundingPoints: positions.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
    }

    @MainActor @Test func changingLineCapRedrawsLayerTree() {
        let layer = CAShapeLayer()
        CALayer.layerTreeIsDirty = false

        layer.lineCap = .round

        #expect(CALayer.layerTreeIsDirty)
    }

    @MainActor @Test func strokeFollowsPathWidthAndCapSetAfterDrawing() throws {
        let screen = GPUScreen(pixelSize: { GPUPixelSize(width: 200, height: 100) }, draw: { _ in true })
        let renderer = GPURenderer(device: try #require(GPU.device), screen: screen)
        let layer = CAShapeLayer()
        layer.strokeColor = .red
        layer.path = line(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 60, y: 20))

        #expect(try strokeBounds(of: layer, drawnBy: renderer) == CGRect(x: 10, y: 19.5, width: 50, height: 1))

        layer.lineWidth = 4
        #expect(try strokeBounds(of: layer, drawnBy: renderer) == CGRect(x: 10, y: 18, width: 50, height: 4))

        layer.lineCap = .square
        #expect(try strokeBounds(of: layer, drawnBy: renderer) == CGRect(x: 8, y: 18, width: 54, height: 4))

        layer.path = line(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 90, y: 20))
        #expect(try strokeBounds(of: layer, drawnBy: renderer) == CGRect(x: 8, y: 18, width: 84, height: 4))
    }

    @Test func straightLineIsHalfItsWidthEitherSide() throws {
        let line = subpath([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)], isClosed: false)
        let quads = line.strokeQuads(halfWidth: 2, lineCap: .butt)

        try #require(quads.count == 1)
        #expect(Set(corners(of: quads).map { $0.y }) == [-2, 2])
    }

    @Test func arcChordsShareEdgesWhereTheyMeet() throws {
        let arc = UIBezierPath(arcCenter: .zero, radius: 50, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        let arcSubpath = try #require(arc.cgPath.subpaths.first)
        let quads = arcSubpath.strokeQuads(halfWidth: 5, lineCap: .butt)

        #expect(quads.count == arcSubpath.points.count - 1)
        for (quad, nextQuad) in zip(quads, quads.dropFirst()) {
            #expect(distance(quad.topRight, nextQuad.topLeft) < 0.0001)
            #expect(distance(quad.bottomRight, nextQuad.bottomLeft) < 0.0001)
        }
    }

    @Test func closedSubpathJoinsLastPointToFirst() throws {
        let square = subpath(
            [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)],
            isClosed: true
        )

        let quads = square.strokeQuads(halfWidth: 1, lineCap: .round)

        try #require(quads.count == 4)
        #expect(distance(quads[3].topRight, quads[0].topLeft) < 0.0001)
        #expect(distance(quads[3].bottomRight, quads[0].bottomLeft) < 0.0001)
    }

    @Test func cornerPastMiterLimitIsBeveled() throws {
        let halfWidth: CGFloat = 1
        let corner = CGPoint(x: 100, y: 0)
        let turnBack = subpath([CGPoint(x: 0, y: 0), corner, CGPoint(x: 0, y: 10)], isClosed: false)
        let quads = turnBack.strokeQuads(halfWidth: halfWidth, lineCap: .butt)
        let maximumX = try #require(corners(of: quads).map { $0.x }.max())

        #expect(maximumX <= corner.x + halfWidth)
        #expect(covers(quads, CGPoint(x: 100.03, y: -0.1)))
    }

    @Test func roundCapsAddHalfDiscsPastEndsWithoutOverlappingLine() throws {
        let halfWidth: CGFloat = 10
        let line = subpath([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)], isClosed: false)
        let quads = line.strokeQuads(halfWidth: halfWidth, lineCap: .round)
        let lineAndTwoHalfDiscs = 40 * 2 * halfWidth + .pi * halfWidth * halfWidth

        #expect(area(of: quads) <= lineAndTwoHalfDiscs)
        #expect(area(of: quads) > lineAndTwoHalfDiscs * 0.99)

        let xCoordinates = corners(of: quads).map { $0.x }
        let minimumX = try #require(xCoordinates.min())
        let maximumX = try #require(xCoordinates.max())

        #expect(abs(minimumX + halfWidth) < 0.0001)
        #expect(abs(maximumX - 40 - halfWidth) < 0.0001)
    }

    @Test func squareCapsExtendOpenEndsByHalfTheWidth() throws {
        let halfWidth: CGFloat = 10
        let line = subpath([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)], isClosed: false)
        let quads = line.strokeQuads(halfWidth: halfWidth, lineCap: .square)
        let xCoordinates = corners(of: quads).map { $0.x }
        let minimumX = try #require(xCoordinates.min())
        let maximumX = try #require(xCoordinates.max())

        #expect(abs(minimumX + halfWidth) < 0.0001)
        #expect(abs(maximumX - 40 - halfWidth) < 0.0001)
        #expect(abs(area(of: quads) - (40 + 2 * halfWidth) * 2 * halfWidth) < 0.0001)
    }

    @Test func roundCapWedgesAreAsLongAsArcToleranceAllows() throws {
        let halfWidth: CGFloat = 20
        let line = subpath([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)], isClosed: false)
        let wedges = line.strokeQuads(halfWidth: halfWidth, lineCap: .round).dropFirst()
        let strays = wedges.map { halfWidth - distance(($0.topRight + $0.bottomRight) / 2, $0.topLeft) }
        let farthestStray = try #require(strays.max())

        #expect(farthestStray <= UIBezierPath.arcTolerance)
        #expect(farthestStray > UIBezierPath.arcTolerance / 2)
    }
}
