#if os(Android)
import CVulkan
import VulkanCore
import CAndroidMedia

extension VulkanVideoConverter {
    /// Records drawing `image` over all of `target`, and returns the closure that frees its descriptor set.
    ///
    /// `crop` is the picture's origin and size in texture coordinates. The target's framebuffer is for `renderPass`.
    /// The returned closure runs once the GPU is done.
    func record(
        _ image: VulkanHardwareBufferImage,
        crop: SIMD4<Float>,
        into target: VulkanTexture,
        renderPass: VkRenderPass,
        framebuffer: VkFramebuffer,
        commandBuffer: VkCommandBuffer
    ) -> (@Sendable () -> Void)? {
        guard let targetWidth = UInt32(exactly: target.width), let targetHeight = UInt32(exactly: target.height) else {
            return nil
        }

        let functions = context.functions
        let device = context.device
        let setLayouts: [VulkanNullable<VkDescriptorSetLayout>] = [setLayout]
        var descriptorSet: VulkanNullable<VkDescriptorSet> = VK_NULL_HANDLE
        let allocateResult = VulkanCoreAllocateDescriptorSets(
            functions.vkAllocateDescriptorSets,
            device,
            descriptorPool,
            setLayouts.span,
            &descriptorSet
        )

        guard allocateResult == VK_SUCCESS, let descriptorSet = nonNull(descriptorSet) else {
            return nil
        }

        let imageInfo = VkDescriptorImageInfo(
            sampler: VK_NULL_HANDLE,
            imageView: image.view,
            imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        )

        let images = [imageInfo]
        VulkanCoreWriteImageDescriptors(
            functions.vkUpdateDescriptorSets,
            device,
            descriptorSet,
            VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            images.span
        )

        image.acquireBarrier(in: commandBuffer)

        var clearValue = VkClearValue()
        clearValue.color = VkClearColorValue(float32: (0, 0, 0, 1))

        let extent = VkExtent2D(width: targetWidth, height: targetHeight)
        let area = VkRect2D(offset: VkOffset2D(x: 0, y: 0), extent: extent)
        let clearValues = [clearValue]
        VulkanCoreCmdBeginRenderPass(
            functions.vkCmdBeginRenderPass,
            commandBuffer,
            renderPass,
            framebuffer,
            area,
            clearValues.span,
            VK_SUBPASS_CONTENTS_INLINE
        )

        functions.vkCmdBindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline)

        var descriptorSetHandle: VulkanNullable<VkDescriptorSet> = descriptorSet
        functions.vkCmdBindDescriptorSets(
            commandBuffer,
            VK_PIPELINE_BIND_POINT_GRAPHICS,
            pipelineLayout,
            0,
            1,
            &descriptorSetHandle,
            0,
            nil
        )

        var cropConstants = crop
        functions.vkCmdPushConstants(
            commandBuffer,
            pipelineLayout,
            VkShaderStageFlags(VK_SHADER_STAGE_VERTEX_BIT.rawValue),
            0,
            UInt32(MemoryLayout<SIMD4<Float>>.size),
            &cropConstants
        )

        var viewport = VkViewport(
            x: 0,
            y: 0,
            width: Float(target.width),
            height: Float(target.height),
            minDepth: 0,
            maxDepth: 1
        )

        functions.vkCmdSetViewport(commandBuffer, 0, 1, &viewport)

        var scissor = area
        functions.vkCmdSetScissor(commandBuffer, 0, 1, &scissor)
        functions.vkCmdDraw(commandBuffer, 3, 1, 0, 0)
        functions.vkCmdEndRenderPass(commandBuffer)
        target.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL

        // Gives the image back to the decoder, which writes it again before it is next acquired.
        var releaseBarrier = VkImageMemoryBarrier()
        releaseBarrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        releaseBarrier.srcAccessMask = VkAccessFlags(VK_ACCESS_SHADER_READ_BIT.rawValue)
        releaseBarrier.dstAccessMask = 0
        releaseBarrier.oldLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        releaseBarrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        releaseBarrier.srcQueueFamilyIndex = context.queueFamily
        releaseBarrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_FOREIGN_EXT
        releaseBarrier.image = image.image
        releaseBarrier.subresourceRange = VkImageSubresourceRange(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue),
            baseMipLevel: 0,
            levelCount: 1,
            baseArrayLayer: 0,
            layerCount: 1
        )

        functions.vkCmdPipelineBarrier(
            commandBuffer,
            VkPipelineStageFlags(VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT.rawValue),
            VkPipelineStageFlags(VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT.rawValue),
            0,
            0,
            nil,
            0,
            nil,
            1,
            &releaseBarrier
        )

        let descriptorPool = descriptorPool
        let freeDescriptorSets = freeDescriptorSets
        return {
            var descriptorSetHandle: VulkanNullable<VkDescriptorSet> = descriptorSet
            _ = freeDescriptorSets(device, descriptorPool, 1, &descriptorSetHandle)
        }
    }
}
#endif
