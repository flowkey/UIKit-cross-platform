#if os(Android)
import CVulkan
import VulkanCore

extension VulkanGPUDevice {
    /// Records `pass` into the framebuffer.
    ///
    /// The pass's rectangles are in a `width` x `height` target that the framebuffer holds turned by `transform`.
    func record(
        _ pass: GPUPass,
        renderPass: VkRenderPass,
        pipeline: VkPipeline,
        framebuffer: VkFramebuffer,
        width: Int,
        height: Int,
        transform: VkSurfaceTransformFlagBitsKHR = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
        vertexBuffer: VulkanBuffer?,
        resources: VulkanFrameResources
    ) {
        let functions = context.functions
        let commandBuffer = resources.commandBuffer

        var clearValue = VkClearValue()
        clearValue.color = VkClearColorValue(float32: (0, 0, 0, 0))

        let clearValues = [clearValue]
        let area = pass.area ?? GPUPixelRect(x: 0, y: 0, width: width, height: height)
        let renderArea = Self.turned(area, width: width, height: height, by: transform)
        VulkanCoreCmdBeginRenderPass(
            functions.vkCmdBeginRenderPass,
            commandBuffer,
            renderPass,
            framebuffer,
            renderArea,
            clearValues.span,
            VK_SUBPASS_CONTENTS_INLINE
        )

        defer { functions.vkCmdEndRenderPass(commandBuffer) }
        guard let vertexBuffer, !pass.batches.isEmpty else {
            return
        }

        functions.vkCmdBindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline)
        var buffer: VulkanNullable<VkBuffer> = vertexBuffer.buffer
        var offset: VkDeviceSize = 0
        functions.vkCmdBindVertexBuffers(commandBuffer, 0, 1, &buffer, &offset)

        var quarterTurns: UInt32 = switch transform {
        case VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR: 1
        case VK_SURFACE_TRANSFORM_ROTATE_180_BIT_KHR: 2
        case VK_SURFACE_TRANSFORM_ROTATE_270_BIT_KHR: 3
        default: 0
        }

        let shaderStages = VK_SHADER_STAGE_VERTEX_BIT.rawValue | VK_SHADER_STAGE_FRAGMENT_BIT.rawValue
        functions.vkCmdPushConstants(
            commandBuffer,
            pipelineLayout,
            VkShaderStageFlags(shaderStages),
            0,
            UInt32(MemoryLayout<UInt32>.size),
            &quarterTurns
        )

        let isTurnedSideways = quarterTurns % 2 == 1
        let framebufferWidth = isTurnedSideways ? height : width
        let framebufferHeight = isTurnedSideways ? width : height
        // Clip space is y up. A negative height maps its top onto the target's first row.
        var viewport = VkViewport(
            x: 0,
            y: Float(framebufferHeight),
            width: Float(framebufferWidth),
            height: -Float(framebufferHeight),
            minDepth: 0,
            maxDepth: 1
        )

        functions.vkCmdSetViewport(commandBuffer, 0, 1, &viewport)

        var descriptorSets: [DescriptorKey: VkDescriptorSet] = [:]
        for batch in pass.batches {
            var scissor = renderArea
            if let rect = batch.scissor {
                let x = min(max(rect.x, area.x), area.x + area.width)
                let y = min(max(rect.y, area.y), area.y + area.height)
                let clippedWidth = min(rect.x + rect.width, area.x + area.width) - x
                let clippedHeight = min(rect.y + rect.height, area.y + area.height) - y
                guard clippedWidth > 0, clippedHeight > 0 else {
                    continue
                }

                let clipped = GPUPixelRect(x: x, y: y, width: clippedWidth, height: clippedHeight)
                scissor = Self.turned(clipped, width: width, height: height, by: transform)
            }

            functions.vkCmdSetScissor(commandBuffer, 0, 1, &scissor)

            let texture = batch.texture as? VulkanTexture ?? emptyTexture
            let mask = batch.mask as? VulkanTexture ?? emptyTexture
            let sampler = batch.filter == .trilinear ? trilinearSampler : linearSampler
            let key = DescriptorKey(
                texture: ObjectIdentifier(texture),
                mask: ObjectIdentifier(mask),
                filter: batch.filter
            )

            let descriptorSet: VkDescriptorSet
            if let existingSet = descriptorSets[key] {
                descriptorSet = existingSet
            } else {
                guard let allocatedSet = resources.allocateDescriptorSet(layout: descriptorSetLayout) else {
                    continue
                }

                write(texture: texture, sampler: sampler, mask: mask, into: allocatedSet)
                descriptorSets[key] = allocatedSet
                descriptorSet = allocatedSet
            }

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

            guard
                let vertexCount = UInt32(exactly: batch.vertexCount),
                let firstVertex = UInt32(exactly: batch.firstVertex)
            else {
                continue
            }

            functions.vkCmdDraw(commandBuffer, vertexCount, 1, firstVertex, 0)
        }
    }

    /// Where `rect`, in a `width` x `height` target, lands in that target's pixels turned clockwise by `transform`.
    static func turned(
        _ rect: GPUPixelRect,
        width: Int,
        height: Int,
        by transform: VkSurfaceTransformFlagBitsKHR
    ) -> VkRect2D {
        let right = width - rect.x - rect.width
        let bottom = height - rect.y - rect.height
        let (x, y, turnedWidth, turnedHeight) = switch transform {
        case VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR: (bottom, rect.x, rect.height, rect.width)
        case VK_SURFACE_TRANSFORM_ROTATE_180_BIT_KHR: (right, bottom, rect.width, rect.height)
        case VK_SURFACE_TRANSFORM_ROTATE_270_BIT_KHR: (rect.y, right, rect.height, rect.width)
        default: (rect.x, rect.y, rect.width, rect.height)
        }

        let offset = VkOffset2D(x: Int32(clamping: x), y: Int32(clamping: y))
        let extent = VkExtent2D(width: UInt32(clamping: turnedWidth), height: UInt32(clamping: turnedHeight))
        return VkRect2D(offset: offset, extent: extent)
    }

    private func write(texture: VulkanTexture, sampler: VkSampler, mask: VulkanTexture, into set: VkDescriptorSet) {
        let layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        let images = [
            VkDescriptorImageInfo(sampler: sampler, imageView: texture.view, imageLayout: layout),
            VkDescriptorImageInfo(sampler: linearSampler, imageView: mask.view, imageLayout: layout),
        ]

        VulkanCoreWriteImageDescriptors(
            context.functions.vkUpdateDescriptorSets,
            context.device,
            set,
            VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            images.span
        )
    }
}

/// Batches drawing with the same texture, mask and sampler share a descriptor set within a pass.
private struct DescriptorKey: Hashable {
    let texture: ObjectIdentifier
    let mask: ObjectIdentifier
    let filter: GPUSamplerFilter
}
#endif
