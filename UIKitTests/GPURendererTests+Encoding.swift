#if os(macOS)
import GPUCore
import QuartzCore
import XCTest
@testable import UIKit

extension GPURendererTests {
    func testAFrameWithoutADrawableStillDrawsIntoTextures() throws {
        let renderer = try makeRenderer()
        let device = try XCTUnwrap(GPU.device)
        let encoder = try XCTUnwrap(GPUFrameEncoder(device: device))
        let image = try XCTUnwrap(CGImage(width: 4, height: 4))
        let texture = try XCTUnwrap(image.texture)

        let frame = try recordFrame(with: renderer) {
            renderer.drawIntoTexture(image) {
                renderer.fill(CGRect(x: 0, y: 0, width: 4, height: 4), with: .red, cornerRadius: 0, maskedCorners: .all)
            }
        }

        // A surface with no pixels has no drawable, as during a resize.
        let noPixels = GPUPixelSize(width: 0, height: 0)
        XCTAssertFalse(encoder.draw(frame, into: CAMetalLayer(), size: noPixels))
        device.waitUntilIdle()

        let pixels = try XCTUnwrap(device.readPixels(of: texture))
        XCTAssertEqual(Array(pixels.prefix(4)), [255, 0, 0, 255])
    }
}
#endif
