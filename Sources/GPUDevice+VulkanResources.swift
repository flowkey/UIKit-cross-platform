#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

/// Vulkan objects whose last user went away, destroyed once the frames that may still use them have finished.
///
/// Textures can be released on any thread, so the list is behind a mutex.
final class VulkanRetirement: Sendable {
    private let pending = Mutex<[@Sendable () -> Void]>([])

    func retire(_ destroy: @escaping @Sendable () -> Void) {
        pending.withLock { $0.append(destroy) }
    }

    func takeAll() -> [@Sendable () -> Void] {
        pending.withLock { taken in
            defer { taken.removeAll() }
            return taken
        }
    }
}

final class VulkanTexture: GPUTexture, @unchecked Sendable {
    let context: VulkanContext
    let image: VkImage
    let view: VkImageView
    let allocation: VulkanMemory.Allocation
    let vulkanFormat: VkFormat

    let width: Int
    let height: Int
    let format: GPUTextureFormat
    let mipLevelCount: Int
    let isRenderTarget: Bool

    /// The layout every recorded command leaves the image in, as of the last recorded one.
    var layout = VK_IMAGE_LAYOUT_UNDEFINED
    /// For drawing into it with the offscreen render pass. Made with the first pass into it.
    var framebuffer: VkFramebuffer?
    private let retirement: VulkanRetirement

    init(
        context: VulkanContext,
        image: VkImage,
        view: VkImageView,
        allocation: VulkanMemory.Allocation,
        vulkanFormat: VkFormat,
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipLevelCount: Int,
        isRenderTarget: Bool,
        retirement: VulkanRetirement
    ) {
        self.context = context
        self.image = image
        self.view = view
        self.allocation = allocation
        self.vulkanFormat = vulkanFormat
        self.width = width
        self.height = height
        self.format = format
        self.mipLevelCount = mipLevelCount
        self.isRenderTarget = isRenderTarget
        self.retirement = retirement
    }

    deinit {
        let context = context
        let image = image
        let view = view
        let allocation = allocation
        let framebuffer = framebuffer

        retirement.retire {
            let functions = context.functions
            let device = context.device
            if let framebuffer {
                functions.vkDestroyFramebuffer(device, framebuffer, nil)
            }

            functions.vkDestroyImageView(device, view, nil)
            functions.vkDestroyImage(device, image, nil)
            VulkanMemory.free(allocation, device: device, functions: functions)
        }
    }
}

/// A buffer bound to its own memory, mapped when host visible.
struct VulkanBuffer {
    let buffer: VkBuffer
    let allocation: VulkanMemory.Allocation
    let mapped: UnsafeMutableRawPointer?
    let byteCount: Int

    static func make(
        context: VulkanContext,
        byteCount: Int,
        usage: VkBufferUsageFlagBits,
        memoryUse: VulkanMemory.Use
    ) -> VulkanBuffer? {
        let functions = context.functions
        let device = context.device

        var bufferInfo = VkBufferCreateInfo()
        bufferInfo.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
        bufferInfo.size = VkDeviceSize(max(byteCount, 4))
        bufferInfo.usage = VkBufferUsageFlags(usage.rawValue)
        bufferInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE

        var buffer: VulkanNullable<VkBuffer> = VK_NULL_HANDLE
        guard
            functions.vkCreateBuffer(device, &bufferInfo, nil, &buffer) == VK_SUCCESS,
            let buffer = nonNull(buffer)
        else {
            return nil
        }

        var requirements = VkMemoryRequirements()
        functions.vkGetBufferMemoryRequirements(device, buffer, &requirements)
        guard
            let allocation = context.memory.allocate(
                requirements,
                for: memoryUse,
                device: device,
                functions: functions
            ),
            functions.vkBindBufferMemory(device, buffer, allocation.memory, 0) == VK_SUCCESS
        else {
            functions.vkDestroyBuffer(device, buffer, nil)
            return nil
        }

        var mapped: UnsafeMutableRawPointer?
        if memoryUse != .geometry {
            let wholeSize = VkDeviceSize(VK_WHOLE_SIZE)
            guard functions.vkMapMemory(device, allocation.memory, 0, wholeSize, 0, &mapped) == VK_SUCCESS else {
                functions.vkDestroyBuffer(device, buffer, nil)
                VulkanMemory.free(allocation, device: device, functions: functions)
                return nil
            }
        }

        return VulkanBuffer(buffer: buffer, allocation: allocation, mapped: mapped, byteCount: byteCount)
    }

    func destroy(context: VulkanContext) {
        context.functions.vkDestroyBuffer(context.device, buffer, nil)
        VulkanMemory.free(allocation, device: context.device, functions: context.functions)
    }
}
#endif
