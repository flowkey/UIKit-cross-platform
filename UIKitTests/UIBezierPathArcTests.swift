import Darwin
import GPUCore
import Testing
@testable import UIKit

struct UIBezierPathArcTests {
    private let center = CGPoint(x: 100, y: 50)
    private let radius: CGFloat = 40

    private func arcPoints(from startAngle: CGFloat, to endAngle: CGFloat, clockwise: Bool) -> [CGPoint] {
        let arc = UIBezierPath(
            arcCenter: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: clockwise
        )

        return arc.cgPath.subpaths.flatMap { $0.points }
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

    @MainActor private func strokedVertexCount(of path: UIBezierPath) throws -> Int {
        let screen = GPUScreen(pixelSize: { GPUPixelSize(width: 200, height: 100) }, draw: { _ in true })
        let renderer = GPURenderer(device: try #require(GPU.device), screen: screen)
        let layer = CAShapeLayer()
        layer.strokeColor = .red
        layer.path = path.cgPath

        try #require(renderer.beginFrame(pointSize: CGSize(width: 100, height: 50)))
        layer.renderContent(at: .zero, opacity: 1, renderer: renderer)
        return renderer.frame.vertices.count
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

        #expect(abs(length(of: points) - radius * 3 * .pi / 2) < 1)
        #expect(points.contains { $0.y < center.y })
    }

    @Test func fullTurnDrawsWholeCircle() {
        let points = arcPoints(from: 0, to: 2 * .pi, clockwise: true)

        #expect(abs(length(of: points) - radius * 2 * .pi) < 1)
    }

    @Test func chordsAreAsLongAsArcToleranceAllows() throws {
        let points = arcPoints(from: 0, to: 5, clockwise: true)
        let strays = zip(points, points.dropFirst()).map { radius - distance(($0.0 + $0.1) / 2, center) }
        let farthestStray = try #require(strays.max())

        #expect(farthestStray <= UIBezierPath.arcTolerance)
        #expect(farthestStray > UIBezierPath.arcTolerance / 2)
    }

    @Test func hugeArcIsCappedAtMaximumArcChordCount() throws {
        let arc = UIBezierPath(arcCenter: center, radius: 1e12, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
        let points = try #require(arc.cgPath.subpaths.first).points

        #expect(points.count == UIBezierPath.maximumArcChordCount + 1)
    }

    @MainActor @Test(arguments: [CGFloat.infinity, .nan])
    func arcWithNonFiniteRadiusIsEmpty(radius: CGFloat) throws {
        let arc = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: 1, clockwise: true)

        #expect(arc.cgPath.subpaths.isEmpty)
        #expect(try strokedVertexCount(of: arc) == 0)
    }

    @MainActor @Test(arguments: [CGFloat.infinity, -.infinity, .nan])
    func arcWithNonFiniteAngleIsEmpty(angle: CGFloat) throws {
        let fromAngle = UIBezierPath(arcCenter: center, radius: radius, startAngle: angle, endAngle: 1, clockwise: true)
        let toAngle = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: angle, clockwise: true)

        #expect(fromAngle.cgPath.subpaths.isEmpty)
        #expect(toAngle.cgPath.subpaths.isEmpty)
        #expect(try strokedVertexCount(of: fromAngle) == 0)
        #expect(try strokedVertexCount(of: toAngle) == 0)
    }
}
