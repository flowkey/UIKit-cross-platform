import Foundation
import Testing
@testable import UIKit

struct CAShapeLayerStrokeTests {
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    /// Each quad is drawn as the triangles (0, 1, 2) and (2, 1, 3).
    private func area(of quads: [[CGPoint]]) -> CGFloat {
        func triangleArea(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            abs((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
        }
        return quads.reduce(0) { $0 + triangleArea($1[0], $1[1], $1[2]) + triangleArea($1[2], $1[1], $1[3]) }
    }

    private func subpath(_ points: [CGPoint], isClosed: Bool = false) -> CGPath.Subpath {
        CGPath.Subpath(points: points, isClosed: isClosed)
    }

    @MainActor @Test func changingLineCapRedrawsLayerTree() {
        let layer = CAShapeLayer()
        CALayer.layerTreeIsDirty = false

        layer.lineCap = .round

        #expect(CALayer.layerTreeIsDirty)
    }

    @Test func straightLineIsHalfItsWidthEitherSide() throws {
        let quads = subpath([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)]).strokeQuads(halfWidth: 2, roundCaps: false)

        try #require(quads.count == 1)
        #expect(Set(quads[0].map { $0.y }) == [-2, 2])
    }

    @Test func arcChordsShareEdgesWhereTheyMeet() throws {
        let arc = try #require(
            UIBezierPath(arcCenter: .zero, radius: 50, startAngle: 0, endAngle: .pi / 2, clockwise: true).cgPath.subpaths.first
        )
        let quads = arc.strokeQuads(halfWidth: 5, roundCaps: false)

        #expect(quads.count == arc.points.count - 1)
        for (quad, nextQuad) in zip(quads, quads.dropFirst()) {
            #expect(distance(quad[1], nextQuad[0]) < 0.0001)
            #expect(distance(quad[3], nextQuad[2]) < 0.0001)
        }
    }

    @Test func closedSubpathJoinsLastPointToFirst() throws {
        let square = subpath(
            [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)],
            isClosed: true
        )
        let quads = square.strokeQuads(halfWidth: 1, roundCaps: true)

        try #require(quads.count == 4)
        #expect(distance(quads[3][1], quads[0][0]) < 0.0001)
        #expect(distance(quads[3][3], quads[0][2]) < 0.0001)
    }

    @Test func roundCapsAddHalfDiscsPastEndsWithoutOverlappingLine() throws {
        let halfWidth: CGFloat = 10
        let quads = subpath([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]).strokeQuads(halfWidth: halfWidth, roundCaps: true)
        let lineAndTwoHalfDiscs = 40 * 2 * halfWidth + .pi * halfWidth * halfWidth

        #expect(area(of: quads) <= lineAndTwoHalfDiscs)
        #expect(area(of: quads) > lineAndTwoHalfDiscs * 0.99)

        let xCoordinates = quads.joined().map { $0.x }
        let minimumX = try #require(xCoordinates.min())
        let maximumX = try #require(xCoordinates.max())
        #expect(abs(minimumX + halfWidth) < 0.0001)
        #expect(abs(maximumX - 40 - halfWidth) < 0.0001)
    }
}
