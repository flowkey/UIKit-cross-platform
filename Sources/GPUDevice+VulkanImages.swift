#if os(Android)
import CVulkan
import VulkanCore

extension VulkanTexture {
    /// An image with its memory and view, its contents undefined.
    ///
    /// It takes no device, so the device can make its empty texture before it is fully initialized.
    static func make(
        context: VulkanContext,
        retirement: VulkanRetirement,
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipLevelCount: Int,
        isRenderTarget: Bool
    ) -> VulkanTexture? {
        guard
            let extentWidth = UInt32(exactly: width),
            let extentHeight = UInt32(exactly: height),
            let mipLevels = UInt32(exactly: mipLevelCount)
        else {
            return nil
        }

        let functions = context.functions
        let device = context.device
        let vulkanFormat = Self.vulkanFormat(format)

        let transferUsage = VK_IMAGE_USAGE_TRANSFER_DST_BIT.rawValue | VK_IMAGE_USAGE_TRANSFER_SRC_BIT.rawValue
        var usage = VK_IMAGE_USAGE_SAMPLED_BIT.rawValue | transferUsage
        if isRenderTarget {
            usage |= VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue
        }

        var imageInfo = VkImageCreateInfo()
        imageInfo.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        imageInfo.imageType = VK_IMAGE_TYPE_2D
        imageInfo.format = vulkanFormat
        imageInfo.extent = VkExtent3D(width: extentWidth, height: extentHeight, depth: 1)
        imageInfo.mipLevels = mipLevels
        imageInfo.arrayLayers = 1
        imageInfo.samples = VK_SAMPLE_COUNT_1_BIT
        imageInfo.tiling = VK_IMAGE_TILING_OPTIMAL
        imageInfo.usage = VkImageUsageFlags(usage)
        imageInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        imageInfo.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED

        var image: VulkanNullable<VkImage> = VK_NULL_HANDLE
        guard functions.vkCreateImage(device, &imageInfo, nil, &image) == VK_SUCCESS, let image = nonNull(image) else {
            return nil
        }

        var requirements = VkMemoryRequirements()
        functions.vkGetImageMemoryRequirements(device, image, &requirements)
        guard
            let allocation = context.memory.allocate(
                requirements,
                for: .geometry,
                device: device,
                functions: functions
            ),
            functions.vkBindImageMemory(device, image, allocation.memory, 0) == VK_SUCCESS
        else {
            functions.vkDestroyImage(device, image, nil)
            return nil
        }

        var viewInfo = VkImageViewCreateInfo()
        viewInfo.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO
        viewInfo.image = image
        viewInfo.viewType = VK_IMAGE_VIEW_TYPE_2D
        viewInfo.format = vulkanFormat
        viewInfo.components = Self.swizzle(format)
        viewInfo.subresourceRange = VkImageSubresourceRange(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            baseMipLevel: 0,
            levelCount: mipLevels,
            baseArrayLayer: 0,
            layerCount: 1
        )

        var view: VulkanNullable<VkImageView> = VK_NULL_HANDLE
        guard functions.vkCreateImageView(device, &viewInfo, nil, &view) == VK_SUCCESS, let view = nonNull(view) else {
            functions.vkDestroyImage(device, image, nil)
            VulkanMemory.free(allocation, device: device, functions: functions)
            return nil
        }

        return VulkanTexture(
            context: context,
            image: image,
            view: view,
            allocation: allocation,
            vulkanFormat: vulkanFormat,
            width: width,
            height: height,
            format: format,
            mipLevelCount: mipLevelCount,
            isRenderTarget: isRenderTarget,
            retirement: retirement
        )
    }

    private static func vulkanFormat(_ format: GPUTextureFormat) -> VkFormat {
        switch format {
        case .rgba8: VK_FORMAT_R8G8B8A8_UNORM
        case .bgra8: VK_FORMAT_B8G8R8A8_UNORM
        case .luminanceAlpha8: VK_FORMAT_R8G8_UNORM
        case .alpha8: VK_FORMAT_R8_UNORM
        }
    }

    /// Samples luminance-alpha as (l, l, l, a) and alpha as (0, 0, 0, a), as `GL_LUMINANCE_ALPHA` and `GL_ALPHA` did.
    private static func swizzle(_ format: GPUTextureFormat) -> VkComponentMapping {
        switch format {
        case .rgba8, .bgra8:
            VkComponentMapping(
                r: VK_COMPONENT_SWIZZLE_IDENTITY,
                g: VK_COMPONENT_SWIZZLE_IDENTITY,
                b: VK_COMPONENT_SWIZZLE_IDENTITY,
                a: VK_COMPONENT_SWIZZLE_IDENTITY
            )

        case .luminanceAlpha8:
            VkComponentMapping(
                r: VK_COMPONENT_SWIZZLE_R,
                g: VK_COMPONENT_SWIZZLE_R,
                b: VK_COMPONENT_SWIZZLE_R,
                a: VK_COMPONENT_SWIZZLE_G
            )

        case .alpha8:
            VkComponentMapping(
                r: VK_COMPONENT_SWIZZLE_ZERO,
                g: VK_COMPONENT_SWIZZLE_ZERO,
                b: VK_COMPONENT_SWIZZLE_ZERO,
                a: VK_COMPONENT_SWIZZLE_R
            )
        }
    }
}
#endif
