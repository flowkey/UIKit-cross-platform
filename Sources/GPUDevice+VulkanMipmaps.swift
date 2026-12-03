#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

extension VulkanGPUDevice {
    func mipmappedCopy(of texture: GPUTexture) -> GPUTexture? {
        guard let source = texture as? VulkanTexture else {
            return nil
        }

        let copy = makeTexture(
            width: source.width,
            height: source.height,
            format: source.format,
            mipmapped: true,
            isRenderTarget: false,
            pixels: nil,
            bytesPerRow: 0
        )

        guard let copy = copy as? VulkanTexture else {
            return nil
        }

        pendingCommands.append { [unowned self] commandBuffer in
            transition(source, to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, in: commandBuffer)
            transition(copy, to: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, in: commandBuffer)

            var region = VkImageCopy()
            region.srcSubresource = Self.colorLayers(mipLevel: 0)
            region.dstSubresource = Self.colorLayers(mipLevel: 0)
            region.extent = VkExtent3D(
                width: UInt32(clamping: source.width),
                height: UInt32(clamping: source.height),
                depth: 1
            )

            context.functions.vkCmdCopyImage(
                commandBuffer,
                source.image,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                copy.image,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &region
            )

            transition(source, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
            finishLevels(of: copy, in: commandBuffer)
        }

        return copy
    }

    /// Generates the other mip levels from level 0 and leaves every level ready for sampling.
    ///
    /// Level 0 starts in `TRANSFER_DST_OPTIMAL`. Each level is blitted from the one before at half its size.
    func finishLevels(of texture: VulkanTexture, in commandBuffer: VkCommandBuffer) {
        let functions = context.functions
        var width = Int32(clamping: texture.width)
        var height = Int32(clamping: texture.height)

        for level in 1 ..< max(texture.mipLevelCount, 1) {
            barrier(
                texture,
                level: level - 1,
                from: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                in: commandBuffer
            )

            let nextWidth = max(width / 2, 1)
            let nextHeight = max(height / 2, 1)

            var blit = VkImageBlit()
            blit.srcSubresource = Self.colorLayers(mipLevel: UInt32(clamping: level - 1))
            blit.srcOffsets = (VkOffset3D(x: 0, y: 0, z: 0), VkOffset3D(x: width, y: height, z: 1))
            blit.dstSubresource = Self.colorLayers(mipLevel: UInt32(clamping: level))
            blit.dstOffsets = (VkOffset3D(x: 0, y: 0, z: 0), VkOffset3D(x: nextWidth, y: nextHeight, z: 1))

            functions.vkCmdBlitImage(
                commandBuffer,
                texture.image,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                texture.image,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &blit,
                VK_FILTER_LINEAR
            )

            barrier(
                texture,
                level: level - 1,
                from: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                in: commandBuffer
            )

            width = nextWidth
            height = nextHeight
        }

        barrier(
            texture,
            level: texture.mipLevelCount - 1,
            from: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            in: commandBuffer
        )

        texture.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
    }

    /// The color aspect of one mip level of a single-layer image.
    static func colorLayers(mipLevel: UInt32) -> VkImageSubresourceLayers {
        VkImageSubresourceLayers(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            mipLevel: mipLevel,
            baseArrayLayer: 0,
            layerCount: 1
        )
    }

    /// Moves every level of `texture` to `layout`, after everything recorded before.
    func transition(_ texture: VulkanTexture, to layout: VkImageLayout, in commandBuffer: VkCommandBuffer) {
        if texture.layout == layout {
            return
        }

        barrier(texture, levels: 0 ..< texture.mipLevelCount, from: texture.layout, to: layout, in: commandBuffer)
        texture.layout = layout
    }

    private func barrier(
        _ texture: VulkanTexture,
        level: Int,
        from old: VkImageLayout,
        to new: VkImageLayout,
        in commandBuffer: VkCommandBuffer
    ) {
        barrier(texture, levels: level ..< level + 1, from: old, to: new, in: commandBuffer)
    }

    /// A full barrier between all commands.
    ///
    /// These run a few times a frame at most, so a more precise barrier buys nothing.
    private func barrier(
        _ texture: VulkanTexture,
        levels: Range<Int>,
        from old: VkImageLayout,
        to new: VkImageLayout,
        in commandBuffer: VkCommandBuffer
    ) {
        var barrier = VkImageMemoryBarrier()
        barrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        barrier.srcAccessMask = VkAccessFlags(VK_ACCESS_MEMORY_WRITE_BIT.rawValue)
        barrier.dstAccessMask = VkAccessFlags(VK_ACCESS_MEMORY_READ_BIT.rawValue | VK_ACCESS_MEMORY_WRITE_BIT.rawValue)
        barrier.oldLayout = old
        barrier.newLayout = new
        barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        barrier.image = texture.image
        barrier.subresourceRange = VkImageSubresourceRange(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            baseMipLevel: UInt32(clamping: levels.lowerBound),
            levelCount: UInt32(clamping: levels.count),
            baseArrayLayer: 0,
            layerCount: 1
        )

        let allCommands = VkPipelineStageFlags(VK_PIPELINE_STAGE_ALL_COMMANDS_BIT.rawValue)
        context.functions.vkCmdPipelineBarrier(commandBuffer, allCommands, allCommands, 0, 0, nil, 0, nil, 1, &barrier)
    }
}
#endif
