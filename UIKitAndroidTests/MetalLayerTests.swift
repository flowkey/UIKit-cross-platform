#if os(Android)
internal import GPUCore
internal import GPUCoreVulkan
import Testing
@testable import UIKit

@MainActor
struct MetalLayerTests {
    /// Only a drawable's texture is a Metal texture, so no other texture claims a layer's pixel format.
    @Test func aTextureThatIsNoDrawableIsNoMetalTexture() throws {
        let device = try #require(GPU.device)
        let descriptor = GPUTextureDescriptor(
            width: 4,
            height: 4,
            format: .alpha8Unorm,
            isMipmapped: false,
            sampleCount: 1,
            usage: [.sampled]
        )

        let texture = try #require(device.makeTexture(descriptor))
        #expect((texture as AnyObject) as? any MTLTexture == nil)
    }

    @Test(arguments: [MTLPixelFormat.bgra8Unorm, .rgba8Unorm])
    func aDrawableIsInTheLayersPixelFormat(pixelFormat: MTLPixelFormat) throws {
        let layer = CAMetalLayer()
        layer.pixelFormat = pixelFormat
        layer.drawableSize = CGSize(width: 8, height: 4)

        let drawable = try #require(layer.nextDrawable())
        #expect(drawable.texture.pixelFormat == pixelFormat)
        #expect(drawable.texture.width == 8)
        #expect(drawable.texture.height == 4)
    }

    /// A replaced drawable comes back once the frames submitted so far have finished, and none were.
    @Test func aReplacedDrawableIsReused() throws {
        let layer = CAMetalLayer()
        layer.drawableSize = CGSize(width: 8, height: 4)

        let first = try #require(layer.nextDrawable())
        first.present()
        let second = try #require(layer.nextDrawable())
        second.present()

        let third = try #require(layer.nextDrawable())
        #expect(third.texture.vulkanTexture === first.texture.vulkanTexture)
        #expect(third.texture.vulkanTexture !== second.texture.vulkanTexture)
    }
}
#endif
