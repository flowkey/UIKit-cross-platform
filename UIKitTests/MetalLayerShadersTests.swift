#if os(macOS)
import Metal
import Testing
@testable import UIKit

struct MetalLayerShadersTests {
    @Test func layerShadersCompile() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: MetalLayerShaders.source, options: nil)
        #expect(library.makeFunction(name: "layerVertex") != nil)
        #expect(library.makeFunction(name: "layerFragment") != nil)
    }
}
#endif
