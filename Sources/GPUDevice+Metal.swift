#if os(macOS)
import Metal
import QuartzCore
import class AppKit.NSView

final class MetalTexture: GPUTexture {
    let texture: any MTLTexture
    var width: Int { texture.width }
    var height: Int { texture.height }
    let format: GPUTextureFormat
    var mipLevelCount: Int { texture.mipmapLevelCount }

    init(_ texture: any MTLTexture, format: GPUTextureFormat) {
        self.texture = texture
        self.format = format
    }
}

/// The renderer's device on Metal.
///
/// It draws into a `CAMetalLayer` that hosts the window's content view.
@MainActor
final class MetalGPUDevice: GPUDevice {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let library: any MTLLibrary
    var pipelines: [MTLPixelFormat: any MTLRenderPipelineState] = [:]

    let linearSampler: any MTLSamplerState
    let trilinearSampler: any MTLSamplerState
    /// Bound where a batch has no texture or mask, so the shader's bindings are always valid.
    let emptyTexture: any MTLTexture

    /// Copies and mipmap generation for the next frame, run before its passes.
    var pendingBlits: [(any MTLBlitCommandEncoder) -> Void] = []
    var screenLayer: CAMetalLayer?

    let maxTextureSize = 16384

    init?() {
        guard
            let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: MetalLayerShaders.source, options: nil)
        else {
            return nil
        }

        self.device = device
        self.queue = queue
        self.library = library

        func sampler(mipmapped: Bool) -> (any MTLSamplerState)? {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = .linear
            descriptor.magFilter = .linear
            descriptor.mipFilter = mipmapped ? .linear : .notMipmapped
            descriptor.sAddressMode = .clampToEdge
            descriptor.tAddressMode = .clampToEdge

            return device.makeSamplerState(descriptor: descriptor)
        }

        let emptyDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )

        guard
            let linearSampler = sampler(mipmapped: false),
            let trilinearSampler = sampler(mipmapped: true),
            let emptyTexture = device.makeTexture(descriptor: emptyDescriptor)
        else {
            return nil
        }

        self.linearSampler = linearSampler
        self.trilinearSampler = trilinearSampler
        self.emptyTexture = emptyTexture
    }

    /// Makes `view`'s backing layer the screen.
    func attach(to view: NSView, scale: CGFloat) {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = false
        layer.contentsScale = scale

        view.wantsLayer = true
        view.layer = layer
        screenLayer = layer
    }

    func detachScreen() {
        screenLayer = nil
    }

    /// Metal frees a texture itself once the command buffers using it have completed.
    func freeReleasedResources() {}

    var screenPixelSize: (width: Int, height: Int)? {
        guard let screenLayer else {
            return nil
        }

        let size = screenLayer.bounds.size
        let width = Int(clamping: (size.width * screenLayer.contentsScale).rounded())
        let height = Int(clamping: (size.height * screenLayer.contentsScale).rounded())
        guard width > 0, height > 0 else {
            return nil
        }

        return (width, height)
    }
}
#endif
