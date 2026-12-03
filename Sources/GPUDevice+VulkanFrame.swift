#if os(Android)
import CVulkan
import VulkanCore

/// What one frame in flight owns.
///
/// That is its command buffer, the fence it is waited on with, the semaphore its swapchain image arrives on, its vertex
/// buffer, its descriptor sets, and what can be destroyed once it has finished.
final class VulkanFrameResources {
    static let framesInFlight = 2
    /// Sets one descriptor pool holds. A frame takes another pool when a pool runs out.
    static let setsPerPool: UInt32 = 256

    let context: VulkanContext
    let commandPool: VkCommandPool
    let commandBuffer: VkCommandBuffer
    let fence: VkFence
    let imageAvailable: VkSemaphore

    var vertexBuffer: VulkanBuffer?
    var descriptorPools: [VkDescriptorPool] = []
    var descriptorPoolsInUse = 0
    var retired: [@Sendable () -> Void] = []
    var staging: [VulkanBuffer] = []

    init?(context: VulkanContext) {
        let functions = context.functions
        let device = context.device

        var poolInfo = VkCommandPoolCreateInfo()
        poolInfo.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        poolInfo.flags = VkCommandPoolCreateFlags(VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT.rawValue)
        poolInfo.queueFamilyIndex = context.queueFamily

        var pool: VulkanNullable<VkCommandPool> = VK_NULL_HANDLE
        guard
            functions.vkCreateCommandPool(device, &poolInfo, nil, &pool) == VK_SUCCESS,
            let pool = nonNull(pool)
        else {
            return nil
        }

        var allocateInfo = VkCommandBufferAllocateInfo()
        allocateInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        allocateInfo.commandPool = pool
        allocateInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        allocateInfo.commandBufferCount = 1

        var commandBuffer: VkCommandBuffer?

        var fenceInfo = VkFenceCreateInfo()
        fenceInfo.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        fenceInfo.flags = VkFenceCreateFlags(VK_FENCE_CREATE_SIGNALED_BIT.rawValue)

        var fence: VulkanNullable<VkFence> = VK_NULL_HANDLE

        var semaphoreInfo = VkSemaphoreCreateInfo()
        semaphoreInfo.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO

        var semaphore: VulkanNullable<VkSemaphore> = VK_NULL_HANDLE

        guard
            functions.vkAllocateCommandBuffers(device, &allocateInfo, &commandBuffer) == VK_SUCCESS,
            let commandBuffer,
            functions.vkCreateFence(device, &fenceInfo, nil, &fence) == VK_SUCCESS,
            let fence = nonNull(fence),
            functions.vkCreateSemaphore(device, &semaphoreInfo, nil, &semaphore) == VK_SUCCESS,
            let semaphore = nonNull(semaphore)
        else {
            functions.vkDestroyCommandPool(device, pool, nil)
            return nil
        }

        self.context = context
        self.commandPool = pool
        self.commandBuffer = commandBuffer
        self.fence = fence
        self.imageAvailable = semaphore
    }

    /// Waits for the frame's last submission, then destroys what it retired and frees its descriptor sets.
    func recycle() {
        let functions = context.functions
        let device = context.device
        var fences: VulkanNullable<VkFence> = fence
        _ = functions.vkWaitForFences(device, 1, &fences, VkBool32(VK_TRUE), UInt64.max)

        for destroy in retired {
            destroy()
        }

        retired.removeAll()

        for buffer in staging {
            buffer.destroy(context: context)
        }

        staging.removeAll()

        for pool in descriptorPools {
            _ = functions.vkResetDescriptorPool(device, pool, 0)
        }

        descriptorPoolsInUse = descriptorPools.isEmpty ? 0 : 1
    }

    /// A vertex buffer of at least `byteCount` bytes, grown to twice what is needed when too small.
    func vertexBuffer(byteCount: Int) -> VulkanBuffer? {
        if let vertexBuffer, vertexBuffer.byteCount >= byteCount {
            return vertexBuffer
        }

        if let previousBuffer = vertexBuffer {
            retired.append { [context] in previousBuffer.destroy(context: context) }
        }

        vertexBuffer = VulkanBuffer.make(
            context: context,
            byteCount: max(byteCount * 2, 64 * 1024),
            usage: VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
            memoryUse: .staging
        )

        return vertexBuffer
    }

    func allocateDescriptorSet(layout: VkDescriptorSetLayout) -> VkDescriptorSet? {
        let functions = context.functions
        let device = context.device
        while true {
            let poolIndex = descriptorPoolsInUse - 1
            let poolInUse = descriptorPools.indices.contains(poolIndex) ? descriptorPools[poolIndex] : nil
            guard let pool = poolInUse ?? makeDescriptorPool() else {
                return nil
            }

            if poolInUse == nil {
                descriptorPools.append(pool)
                descriptorPoolsInUse = descriptorPools.count
            }

            let setLayouts: [VulkanNullable<VkDescriptorSetLayout>] = [layout]
            var descriptorSet: VulkanNullable<VkDescriptorSet> = VK_NULL_HANDLE
            let result = VulkanCoreAllocateDescriptorSets(
                functions.vkAllocateDescriptorSets,
                device,
                pool,
                setLayouts.span,
                &descriptorSet
            )

            if result == VK_SUCCESS {
                return nonNull(descriptorSet)
            }

            // This pool is full, so try the next one, made when there is none.
            descriptorPoolsInUse += 1
        }
    }

    private func makeDescriptorPool() -> VkDescriptorPool? {
        let imageSamplers = VkDescriptorPoolSize(
            type: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            descriptorCount: Self.setsPerPool * 2
        )

        let sizes = [imageSamplers]

        var pool: VulkanNullable<VkDescriptorPool> = VK_NULL_HANDLE
        let result = VulkanCoreCreateDescriptorPool(
            context.functions.vkCreateDescriptorPool,
            context.device,
            0,
            Self.setsPerPool,
            sizes.span,
            &pool
        )

        return result == VK_SUCCESS ? nonNull(pool) : nil
    }
}
#endif
