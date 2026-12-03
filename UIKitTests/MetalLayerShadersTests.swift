#if os(macOS)
import Metal
import XCTest
@testable import UIKit

final class MetalLayerShadersTests: XCTestCase {
    func testLayerShadersCompile() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: MetalLayerShaders.source, options: nil)
        XCTAssertNotNil(library.makeFunction(name: "layerVertex"))
        XCTAssertNotNil(library.makeFunction(name: "layerFragment"))
    }
}
#endif
