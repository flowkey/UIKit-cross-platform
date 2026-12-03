#if os(Android)
import CVulkan
import VulkanCore

/// The pixel formats a `CAMetalLayer` draws in.
public enum MTLPixelFormat {
    case bgra8Unorm, rgba8Unorm
}

/// UIKit's GPU device.
///
/// On Android it is Vulkan, and other renderers draw on it through `vulkanContext`.
public protocol MTLDevice: AnyObject {
    var vulkanContext: VulkanContext { get }
}

/// A texture on UIKit's GPU device.
///
/// On Android it is a Vulkan image. Another renderer on the device's `vulkanContext` draws into it with its own
/// commands on the same queue, and reports the layout it leaves the image in as `vulkanLayout`.
public protocol MTLTexture: AnyObject {
    var width: Int { get }
    var height: Int { get }
    var pixelFormat: MTLPixelFormat { get }
    var vulkanImage: VkImage { get }
    var vulkanImageView: VkImageView { get }
    var vulkanFormat: VkFormat { get }
    var vulkanLayout: VkImageLayout { get set }
}

/// UIKit's GPU device, as Metal's function of the same name returns the system's.
@MainActor
public func MTLCreateSystemDefaultDevice() -> (any MTLDevice)? {
    GPU.device as? VulkanGPUDevice
}

extension VulkanGPUDevice: MTLDevice {
    public nonisolated var vulkanContext: VulkanContext { context }
}

extension VulkanTexture: MTLTexture {
    var pixelFormat: MTLPixelFormat { format == .bgra8 ? .bgra8Unorm : .rgba8Unorm }
    var vulkanImage: VkImage { image }
    var vulkanImageView: VkImageView { view }

    var vulkanLayout: VkImageLayout {
        get { layout }
        set { layout = newValue }
    }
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
        layer.presentedTexture = texture as? GPUTexture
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

    fileprivate var presentedTexture: GPUTexture? {
        didSet {
            CALayer.layerTreeIsDirty = true

            guard
                let replaced = oldValue as? VulkanTexture,
                replaced !== presentedTexture,
                let device = device as? VulkanGPUDevice
            else {
                return
            }

            // Retired closures aren't isolated to the main actor, so the texture comes back through a task.
            device.retirement.retire { [weak self] in
                Task { @MainActor in self?.reuse(replaced) }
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
        guard let device = device as? VulkanGPUDevice else {
            return nil
        }

        let boundsInPixels = CGSize(width: bounds.width * contentsScale, height: bounds.height * contentsScale)
        let size = drawableSize == .zero ? boundsInPixels : drawableSize
        guard let width = Int(exactly: size.width.rounded()), let height = Int(exactly: size.height.rounded()) else {
            return nil
        }

        let format: GPUTextureFormat = pixelFormat == .bgra8Unorm ? .bgra8 : .rgba8

        let reusableIndex = reusableTextures.firstIndex {
            $0.width == width && $0.height == height && $0.format == format
        }

        if let reusableIndex {
            return MetalLayerDrawable(texture: reusableTextures.remove(at: reusableIndex), layer: self)
        }

        let texture = device.makeTexture(
            width: width,
            height: height,
            format: format,
            mipmapped: false,
            isRenderTarget: true,
            pixels: nil,
            bytesPerRow: 0
        )

        guard let texture = texture as? VulkanTexture else {
            return nil
        }

        return MetalLayerDrawable(texture: texture, layer: self)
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
            opacity: opacity
        )
    }
}
#endif
