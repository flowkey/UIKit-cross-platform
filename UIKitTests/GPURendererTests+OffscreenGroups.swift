import XCTest
@testable import UIKit

extension GPURendererTests {
    func testAGroupIsDrawnOffscreenBeforeTheScreenAndCompositedOnce() throws {
        let frame = try recordFrame {
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0, maskedCorners: .all)
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .blue, cornerRadius: 0, maskedCorners: .all)
            renderer.endOffscreenGroup(opacity: 0.5, clip: nil)
        }

        XCTAssertEqual(frame.passes.count, 2)
        XCTAssertNil(frame.passes.last?.target)

        let group = try XCTUnwrap(frame.passes.first?.target)
        XCTAssertEqual(group.width, 200)

        let composite = try XCTUnwrap(frame.passes.last?.batches.last)
        XCTAssertTrue(composite.texture === group)
        XCTAssertEqual(frame.vertices[composite.firstVertex].color.w, 0.5)
    }

    func testAGroupClearsAndCompositesOnlyThePixelsItDrawsInto() throws {
        let frame = try recordFrame {
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.fill(CGRect(x: 10, y: 5, width: 20, height: 10), with: .blue, cornerRadius: 0, maskedCorners: .all)
            renderer.endOffscreenGroup(opacity: 0.5, clip: nil)
        }

        XCTAssertEqual(frame.passes.first?.area, GPUPixelRect(x: 20, y: 10, width: 40, height: 20))

        let composite = try XCTUnwrap(frame.passes.last?.batches.last)
        let topLeft = frame.vertices[composite.firstVertex]
        let bottomRight = frame.vertices[composite.firstVertex + 5]
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.x, topLeft.localAndTexture.y), SIMD2(10, 5))
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.z, topLeft.localAndTexture.w), SIMD2(0.1, 0.1))
        XCTAssertEqual(SIMD2(bottomRight.localAndTexture.z, bottomRight.localAndTexture.w), SIMD2(0.3, 0.3))
    }

    func testAClippedGroupIsCompositedThroughTheClipInLayerCoordinatesSamplingAtTargetPixels() throws {
        let frame = try recordFrame {
            renderer.transform = CATransform3DMakeTranslation(20, 10, 0)
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.fill(
                CGRect(x: -10, y: -10, width: 60, height: 40),
                with: .blue,
                cornerRadius: 0,
                maskedCorners: .all
            )


            let clip = GPUGroupClip(
                rect: CGRect(x: 0, y: 0, width: 40, height: 20),
                roundedRect: CGRect(x: 0, y: 0, width: 40, height: 20),
                cornerRadius: 8,
                maskedCorners: .all,
                mask: nil
            )

            renderer.endOffscreenGroup(opacity: 1, clip: clip)
        }

        let composite = try XCTUnwrap(frame.passes.last?.batches.last)
        XCTAssertEqual(composite.vertexCount, 6)

        let topLeft = frame.vertices[composite.firstVertex]
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.x, topLeft.localAndTexture.y), SIMD2(0, 0))
        XCTAssertEqual(SIMD2(topLeft.localAndTexture.z, topLeft.localAndTexture.w), SIMD2(1 / 200, 1 / 100))
        XCTAssertEqual(SIMD2(topLeft.position.x, topLeft.position.y), SIMD2(-0.6, 0.6))

        let mode = GPUDrawMode(rawValue: Int(topLeft.shape.w))
        XCTAssertEqual(mode, [.textured, .premultipliedTexture, .sampledAtTargetPixel, .roundedClip])
        XCTAssertEqual(topLeft.shapeRect, SIMD4(0, 0, 40, 20))
        XCTAssertEqual(topLeft.shape.x, 8)
    }

    func testAGroupThatDrawsNothingAddsNoPass() throws {
        let frame = try recordFrame {
            XCTAssertTrue(renderer.beginOffscreenGroup())
            renderer.endOffscreenGroup(opacity: 0.5, clip: nil)
        }

        XCTAssertEqual(frame.passes.count, 1)
        XCTAssertNil(frame.passes.first?.target)
    }

    func testEndingAGroupThatWasNeverBegunKeepsDrawingToTheScreen() throws {
        let frame = try recordFrame {
            renderer.endOffscreenGroup(opacity: 0.5, clip: nil)
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0, maskedCorners: .all)
        }

        XCTAssertEqual(frame.passes.count, 1)
        XCTAssertEqual(frame.passes.first?.batches.first?.vertexCount, 6)
    }

    func testAnInfiniteClipIsKeptToTheTarget() throws {
        let frame = try recordFrame {
            renderer.clippingRect = CGRect(x: 10, y: -10, width: .infinity, height: .infinity)
            renderer.fill(CGRect(x: 0, y: 0, width: 10, height: 10), with: .red, cornerRadius: 0, maskedCorners: .all)
        }

        let scissor = try XCTUnwrap(frame.passes.last?.batches.first?.scissor)
        XCTAssertEqual(scissor, GPUPixelRect(x: 20, y: 0, width: 180, height: 100))
    }
}
