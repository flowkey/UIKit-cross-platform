import Foundation
import Testing
@testable import UIKit

struct UIBezierPathArcTests {
    private let center = CGPoint(x: 100, y: 50)
    private let radius: CGFloat = 40

    private func arcPoints(from startAngle: CGFloat, to endAngle: CGFloat, clockwise: Bool) -> [CGPoint] {
        UIBezierPath(arcCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: clockwise)
            .cgPath.subpaths.flatMap { $0.points }
    }

    private func pointOnCircle(at angle: CGFloat) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    private func length(of points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    @Test func arcRunsFromStartAngleToEndAngle() throws {
        let points = arcPoints(from: 0.3, to: 1.2, clockwise: true)
        #expect(distance(try #require(points.first), pointOnCircle(at: 0.3)) < 0.001)
        #expect(distance(try #require(points.last), pointOnCircle(at: 1.2)) < 0.001)
    }

    @Test func everyArcPointLiesOnCircle() {
        for point in arcPoints(from: 0, to: 2, clockwise: true) {
            #expect(abs(distance(point, center) - radius) < 0.001)
        }
    }

    @Test func clockwiseArcRunsThroughIncreasingAngles() {
        let points = arcPoints(from: 0, to: .pi / 2, clockwise: true)
        #expect(abs(length(of: points) - radius * .pi / 2) < 0.1)
    }

    @Test func counterclockwiseArcRunsThroughDecreasingAngles() {
        let points = arcPoints(from: 0, to: .pi / 2, clockwise: false)
        #expect(abs(length(of: points) - radius * 3 * .pi / 2) < 0.1)
        #expect(points.contains { distance($0, pointOnCircle(at: -.pi / 2)) < 1 })
    }

    @Test func fullTurnDrawsWholeCircle() {
        let points = arcPoints(from: 0, to: 2 * .pi, clockwise: true)
        #expect(abs(length(of: points) - radius * 2 * .pi) < 0.1)
    }

    @Test func chordsAreAtMostTwoPointsLong() {
        let points = arcPoints(from: 0, to: 5, clockwise: true)
        #expect(zip(points, points.dropFirst()).allSatisfy { distance($0.0, $0.1) <= 2 })
    }
}
