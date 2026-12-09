import XCTest
@testable import UIKit

extension GPURendererTests {
    func testAGradientIsCoveredByBandsWithTheStopColorsAtTheirLocations() throws {
        let renderer = try makeRenderer()
        let red = SIMD4<Float>(1, 0, 0, 1)
        let blue = SIMD4<Float>(0, 0, 1, 1)
        let frame = try recordFrame(with: renderer) {
            renderer.fillGradient(
                CGRect(x: 0, y: 0, width: 100, height: 50),
                startPoint: CGPoint(x: 0, y: 0.5),
                endPoint: CGPoint(x: 1, y: 0.5),
                colors: [red, blue],
                locations: [0.25, 0.75]
            )
        }

        var area: Float = 0
        for triangle in stride(from: 0, to: frame.vertices.count, by: 3) {
            let vertices = frame.vertices[triangle ..< triangle + 3]
            let first = frame.vertices[triangle].localAndTexture
            let second = frame.vertices[triangle + 1].localAndTexture
            let third = frame.vertices[triangle + 2].localAndTexture
            area += abs((second.x - first.x) * (third.y - first.y) - (third.x - first.x) * (second.y - first.y)) / 2

            for vertex in vertices {
                let x = vertex.localAndTexture.x
                if x <= 25 {
                    XCTAssertEqual(vertex.color, red)
                }
                if x >= 75 {
                    XCTAssertEqual(vertex.color, blue)
                }
                if x == 50 {
                    XCTAssertEqual(vertex.color, SIMD4(0.5, 0, 0.5, 1))
                }
            }
        }

        XCTAssertEqual(area, 100 * 50, accuracy: 0.01)
    }

    func testSnappingPutsTranslatedEdgesOnDevicePixels() throws {
        let renderer = try makeRenderer()
        _ = try recordFrame(with: renderer) {
            renderer.transform = CATransform3DMakeTranslation(0.3, 0, 0)
            let snapped = renderer.pixelSnapped(CGRect(x: 1, y: 0, width: 10, height: 10))

            // The left edge at 1.3 points is 2.6 pixels, so it lands on pixel 3, which is 1.5 points on screen.
            XCTAssertEqual(snapped.minX + 0.3, 1.5, accuracy: 0.0001)
        }
    }

    func testLinesAreMultipliedByTheMask() throws {
        let renderer = try makeRenderer()
        let maskImage = try XCTUnwrap(CGImage(size: CGSize(width: 2, height: 2), sourceData: nil))
        let frame = try recordFrame(with: renderer) {
            renderer.mask = (image: maskImage, frame: CGRect(x: 0, y: 0, width: 50, height: 25))
            renderer.lines(
                [(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 0))],
                offsetBy: .zero,
                color: .red,
                lineThickness: 2
            )
        }

        let drawOptions = frame.vertices.map { GPUDrawOptions(rawValue: Int($0.shape.w)) }
        XCTAssertFalse(drawOptions.isEmpty)
        XCTAssertTrue(drawOptions.allSatisfy { $0.contains(.masked) })
    }

    func testAShadowCutOutOfARectIsItsInvertedShapeOverThatRect() throws {
        let renderer = try makeRenderer()
        let frame = try recordFrame(with: renderer) {
            renderer.shadow(
                CGRect(x: 20, y: 10, width: 60, height: 28),
                color: .black,
                cornerRadius: 14,
                maskedCorners: .all,
                blurRadius: 2.7,
                cutOutOf: CGRect(x: 0, y: 0, width: 100, height: 50)
            )
            renderer.shadow(
                CGRect(x: 0, y: 0, width: 10, height: 10),
                color: .black,
                cornerRadius: 0,
                maskedCorners: .all,
                blurRadius: 2.7
            )
        }

        let cutOut = frame.vertices[0 ..< 6]
        XCTAssertTrue(cutOut.allSatisfy { GPUDrawOptions(rawValue: Int($0.shape.w)).contains(.inverted) })
        XCTAssertTrue(cutOut.allSatisfy { $0.shapeRect == SIMD4(20, 10, 60, 28) })
        XCTAssertEqual(cutOut.map(\.localAndTexture.x).min(), 0)
        XCTAssertEqual(cutOut.map(\.localAndTexture.y).max(), 50)
        XCTAssertFalse(frame.vertices[6...].contains { GPUDrawOptions(rawValue: Int($0.shape.w)).contains(.inverted) })
    }
}
