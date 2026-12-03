#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

extension VulkanGPUDevice {
    func makeTexture(
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipmapped: Bool,
        isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?,
        bytesPerRow: Int
    ) -> GPUTexture? {
        guard width > 0, height > 0, width <= maxTextureSize, height <= maxTextureSize else {
            return nil
        }

        let functions = context.functions
        let device = context.device
        let vulkanFormat = Self.vulkanFormat(format)
        let mipLevelCount = mipmapped ? Int.bitWidth - max(width, height).leadingZeroBitCount : 1

        let transferUsage = VK_IMAGE_USAGE_TRANSFER_DST_BIT.rawValue | VK_IMAGE_USAGE_TRANSFER_SRC_BIT.rawValue
        var usage = VK_IMAGE_USAGE_SAMPLED_BIT.rawValue | transferUsage
        if isRenderTarget {
            usage |= VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue
        }

        var imageInfo = VkImageCreateInfo()
        imageInfo.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        imageInfo.imageType = VK_IMAGE_TYPE_2D
        imageInfo.format = vulkanFormat
        imageInfo.extent = VkExtent3D(width: UInt32(width), height: UInt32(height), depth: 1)
        imageInfo.mipLevels = UInt32(mipLevelCount)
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
            levelCount: UInt32(mipLevelCount),
            baseArrayLayer: 0,
            layerCount: 1
        )

        var view: VulkanNullable<VkImageView> = VK_NULL_HANDLE
        guard functions.vkCreateImageView(device, &viewInfo, nil, &view) == VK_SUCCESS, let view = nonNull(view) else {
            functions.vkDestroyImage(device, image, nil)
            VulkanMemory.free(allocation, device: device, functions: functions)
            return nil
        }

        let texture = VulkanTexture(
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

        if let pixels {
            replacePixels(of: texture, with: pixels, bytesPerRow: bytesPerRow)
        } else {
            pendingCommands.append { [unowned self] commandBuffer in
                transition(texture, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
            }
        }

        return texture
    }

    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int) {
        guard let texture = texture as? VulkanTexture else {
            return
        }

        let packedBytesPerRow = texture.width * texture.format.bytesPerPixel
        let staging = VulkanBuffer.make(
            context: context,
            byteCount: packedBytesPerRow * texture.height,
            usage: VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
            memoryUse: .staging
        )

        guard let staging, let mapped = staging.mapped, let source = pixels.baseAddress else {
            return
        }

        for row in 0 ..< texture.height {
            let destination = mapped + row * packedBytesPerRow
            destination.copyMemory(from: source + row * bytesPerRow, byteCount: packedBytesPerRow)
        }

        pendingStaging.append(staging)
        pendingCommands.append { [unowned self] commandBuffer in
            transition(texture, to: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, in: commandBuffer)

            var region = VkBufferImageCopy()
            region.imageSubresource = Self.colorLayers(mipLevel: 0)
            region.imageExtent = VkExtent3D(width: UInt32(texture.width), height: UInt32(texture.height), depth: 1)

            context.functions.vkCmdCopyBufferToImage(
                commandBuffer,
                staging.buffer,
                texture.image,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &region
            )

            finishLevels(of: texture, in: commandBuffer)
        }
    }

    static func vulkanFormat(_ format: GPUTextureFormat) -> VkFormat {
        switch format {
        case .rgba8: VK_FORMAT_R8G8B8A8_UNORM
        case .bgra8: VK_FORMAT_B8G8R8A8_UNORM
        case .luminanceAlpha8: VK_FORMAT_R8G8_UNORM
        case .alpha8: VK_FORMAT_R8_UNORM
        }
    }

    /// Samples luminance-alpha as (l, l, l, a) and alpha as (0, 0, 0, a), as `GL_LUMINANCE_ALPHA` and `GL_ALPHA` did.
    static func swizzle(_ format: GPUTextureFormat) -> VkComponentMapping {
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
