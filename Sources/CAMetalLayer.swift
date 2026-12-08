#if os(Android)
internal import GPUCore
public import GPUCoreVulkan

/// The pixel formats a `CAMetalLayer` draws in.
public enum MTLPixelFormat {
    case bgra8Unorm, rgba8Unorm

    var textureFormat: GPUTextureFormat {
        switch self {
        case .bgra8Unorm: .bgra8Unorm
        case .rgba8Unorm: .rgba8Unorm
        }
    }
}

/// UIKit's GPU device.
///
/// On Android it is Vulkan. Another renderer makes a `VulkanDevice` of its own on `vulkanContext`, which shares the
/// queue, so what it draws is ready for UIKit's frames that sample it.
public protocol MTLDevice: AnyObject {
    var vulkanContext: VulkanContext { get }
}

/// A drawable's texture on UIKit's GPU device.
///
/// On Android it is a `VulkanTexture` that another renderer's `VulkanDevice` draws into as a render target.
public protocol MTLTexture: AnyObject {
    var width: Int { get }
    var height: Int { get }
    var pixelFormat: MTLPixelFormat { get }
    var vulkanTexture: VulkanTexture { get }
}

/// UIKit's GPU device, as Metal's function of the same name returns the system's.
@MainActor
public func MTLCreateSystemDefaultDevice() -> (any MTLDevice)? {
    GPU.device
}

extension VulkanDevice: MTLDevice {
    public var vulkanContext: VulkanContext { context }
}

/// A drawable's texture, in the pixel format of the layer that made it.
private final class MetalLayerTexture: MTLTexture {
    let vulkanTexture: VulkanTexture
    let pixelFormat: MTLPixelFormat

    init(_ vulkanTexture: VulkanTexture, pixelFormat: MTLPixelFormat) {
        self.vulkanTexture = vulkanTexture
        self.pixelFormat = pixelFormat
    }

    var width: Int { vulkanTexture.width }
    var height: Int { vulkanTexture.height }
}

/// A drawable of a `CAMetalLayer`.
///
/// It is a texture the GPU draws into, which the layer shows once it is presented.
@MainActor
public protocol CAMetalDrawable: AnyObject {
    var texture: any MTLTexture { get }
    var layer: CAMetalLayer { get }
    func present()
}

private final class MetalLayerDrawable: CAMetalDrawable {
    let texture: any MTLTexture
    let layer: CAMetalLayer

    init(texture: any MTLTexture, layer: CAMetalLayer) {
        self.texture = texture
        self.layer = layer
    }

    func present() {
        layer.presentedTexture = texture.vulkanTexture
    }
}

/// A layer whose contents another renderer draws on the GPU.
///
/// `nextDrawable()` gives a texture of `drawableSize`, and the drawable's `present()` shows it.
/// A drawable is never a texture a frame may still sample.
/// A replaced one comes back for reuse only once the frames that may use it have finished.
open class CAMetalLayer: CALayer {
    open var device: (any MTLDevice)?
    open var pixelFormat: MTLPixelFormat = .bgra8Unorm
    /// In pixels. Zero takes the bounds at `contentsScale`.
    open var drawableSize: CGSize = .zero
    /// Accepted for compatibility. A drawable here can always be sampled and copied.
    open var framebufferOnly = true

    /// Textures this layer showed before and no frame uses anymore.
    ///
    /// `nextDrawable()` reuses one when its size matches.
    private var reusableTextures: [VulkanTexture] = []
    private static let reusableTextureLimit = 2

    fileprivate var presentedTexture: VulkanTexture? {
        didSet {
            CALayer.layerTreeIsDirty = true

            guard let replaced = oldValue, let device = GPU.device else {
                return
            }

            if replaced === presentedTexture {
                return
            }

            device.afterSubmittedFrames { [weak self] in
                self?.reuse(replaced)
            }
        }
    }

    private func reuse(_ texture: VulkanTexture) {
        reusableTextures.append(texture)
        if reusableTextures.count > Self.reusableTextureLimit {
            reusableTextures.removeFirst()
        }
    }

    open func nextDrawable() -> (any CAMetalDrawable)? {
        guard let device = GPU.device else {
            return nil
        }

        let boundsInPixels = CGSize(width: bounds.width * contentsScale, height: bounds.height * contentsScale)
        let size = drawableSize == .zero ? boundsInPixels : drawableSize
        guard let width = Int(exactly: size.width.rounded()), let height = Int(exactly: size.height.rounded()) else {
            return nil
        }

        let format = pixelFormat.textureFormat
        let reusableIndex = reusableTextures.firstIndex(where: {
            $0.width == width && $0.height == height && $0.format == format
        })

        if let reusableIndex {
            return makeDrawable(of: reusableTextures.remove(at: reusableIndex))
        }

        let descriptor = GPUTextureDescriptor(
            width: width,
            height: height,
            format: format,
            isMipmapped: false,
            sampleCount: 1,
            usage: [.sampled, .renderTarget]
        )

        guard let texture = device.makeTexture(descriptor) else {
            return nil
        }

        return makeDrawable(of: texture)
    }

    private func makeDrawable(of texture: VulkanTexture) -> MetalLayerDrawable {
        MetalLayerDrawable(texture: MetalLayerTexture(texture, pixelFormat: pixelFormat), layer: self)
    }

    override func renderContent(at origin: CGPoint, opacity: Float, renderer: GPURenderer) {
        guard let presentedTexture else {
            return
        }

        renderer.blit(
            presentedTexture,
            isPremultiplied: true,
            filter: .linear,
            in: CGRect(origin: origin + bounds.origin, size: bounds.size),
            textureRect: GPURenderer.wholeTexture,
            opacity: opacity,
            snapsToPixels: true
        )
    }
}
#endif
