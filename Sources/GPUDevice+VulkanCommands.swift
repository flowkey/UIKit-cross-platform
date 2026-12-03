#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

extension VulkanGPUDevice {
    func freeReleasedResources() {
        _ = context.functions.vkDeviceWaitIdle(context.device)

        for frame in frames {
            frame.recycle()
        }

        for destroy in retirement.takeAll() {
            destroy()
        }
    }

    func readPixels(of texture: GPUTexture) -> [UInt8]? {
        guard let texture = texture as? VulkanTexture else {
            return nil
        }

        let byteCount = texture.width * texture.height * texture.format.bytesPerPixel
        let readBack = VulkanBuffer.make(
            context: context,
            byteCount: byteCount,
            usage: VK_BUFFER_USAGE_TRANSFER_DST_BIT,
            memoryUse: .readBack
        )

        guard let readBack else {
            return nil
        }

        defer { readBack.destroy(context: context) }

        let submitted = submitAndWait { commandBuffer in
            transition(texture, to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, in: commandBuffer)

            var region = VkBufferImageCopy()
            region.imageSubresource = Self.colorLayers(mipLevel: 0)
            region.imageExtent = VkExtent3D(
                width: UInt32(clamping: texture.width),
                height: UInt32(clamping: texture.height),
                depth: 1
            )

            context.functions.vkCmdCopyImageToBuffer(
                commandBuffer,
                texture.image,
                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                readBack.buffer,
                1,
                &region
            )

            transition(texture, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
        }

        guard submitted, let mapped = readBack.mapped else {
            return nil
        }

        let hostCoherent = VkMemoryPropertyFlags(VK_MEMORY_PROPERTY_HOST_COHERENT_BIT.rawValue)
        if readBack.allocation.type.flags & hostCoherent == 0 {
            var range = VkMappedMemoryRange()
            range.sType = VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE
            range.memory = readBack.allocation.memory
            range.size = VkDeviceSize(VK_WHOLE_SIZE)

            _ = context.functions.vkInvalidateMappedMemoryRanges(context.device, 1, &range)
        }

        return texture.format.rgba(UnsafeRawBufferPointer(start: mapped, count: byteCount))
    }

    /// Runs the pending commands and then `record` in a command buffer of their own, and waits for it.
    func submitAndWait(_ record: (VkCommandBuffer) -> Void) -> Bool {
        let functions = context.functions
        let device = context.device

        var poolInfo = VkCommandPoolCreateInfo()
        poolInfo.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        poolInfo.flags = VkCommandPoolCreateFlags(VK_COMMAND_POOL_CREATE_TRANSIENT_BIT.rawValue)
        poolInfo.queueFamilyIndex = context.queueFamily

        var pool: VulkanNullable<VkCommandPool> = VK_NULL_HANDLE
        guard
            functions.vkCreateCommandPool(device, &poolInfo, nil, &pool) == VK_SUCCESS,
            let pool = nonNull(pool)
        else {
            return false
        }

        defer { functions.vkDestroyCommandPool(device, pool, nil) }

        var allocateInfo = VkCommandBufferAllocateInfo()
        allocateInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        allocateInfo.commandPool = pool
        allocateInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        allocateInfo.commandBufferCount = 1

        var commandBuffer: VkCommandBuffer?
        guard
            functions.vkAllocateCommandBuffers(device, &allocateInfo, &commandBuffer) == VK_SUCCESS,
            let commandBuffer
        else {
            return false
        }

        var beginInfo = VkCommandBufferBeginInfo()
        beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        beginInfo.flags = VkCommandBufferUsageFlags(VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)

        guard functions.vkBeginCommandBuffer(commandBuffer, &beginInfo) == VK_SUCCESS else {
            return false
        }

        let staging = recordPendingCommands(into: commandBuffer)
        record(commandBuffer)
        guard functions.vkEndCommandBuffer(commandBuffer) == VK_SUCCESS else {
            return false
        }

        let commandBuffers: [VkCommandBuffer?] = [commandBuffer]
        let result = context.withQueue { queue in
            let submitted = VulkanCoreQueueSubmit(
                functions.vkQueueSubmit,
                queue,
                Span(),
                Span(),
                commandBuffers.span,
                Span(),
                VK_NULL_HANDLE
            )

            return submitted == VK_SUCCESS ? functions.vkQueueWaitIdle(queue) : submitted
        }

        for buffer in staging {
            buffer.destroy(context: context)
        }

        return result == VK_SUCCESS
    }

    /// Records the pending uploads and layout changes, and returns their staging buffers.
    ///
    /// The staging buffers must outlive the command buffer.
    func recordPendingCommands(into commandBuffer: VkCommandBuffer) -> [VulkanBuffer] {
        for command in pendingCommands {
            command(commandBuffer)
        }

        pendingCommands.removeAll()
        defer { pendingStaging.removeAll() }
        return pendingStaging
    }
}
#endif
