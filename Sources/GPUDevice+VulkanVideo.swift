#if os(Android)
import CVulkan
import VulkanCore
import CAndroidMedia

/// Draws decoded video frames into textures as opaque RGB.
///
/// The frames are hardware buffers in a decoder's YCbCr format. The format's conversion is an immutable sampler,
/// so each format has its own descriptor set layout and pipeline.
final class VulkanVideoConverter {
    let sampler: VulkanYcbcrSampler
    let pipeline: VkPipeline

    let context: VulkanContext
    let setLayout: VkDescriptorSetLayout
    let pipelineLayout: VkPipelineLayout
    let descriptorPool: VkDescriptorPool
    let freeDescriptorSets: PFN_vkFreeDescriptorSets

    private static let setsInPool: UInt32 = 16

    init?(format: VulkanHardwareBufferFormat, renderPass: VkRenderPass, context: VulkanContext) {
        let freeDescriptorSets = VulkanLoader.deviceFunction(
            context.instanceFunctions.vkGetDeviceProcAddr,
            context.device,
            "vkFreeDescriptorSets",
            as: PFN_vkFreeDescriptorSets.self
        )

        guard
            let freeDescriptorSets,
            let sampler = VulkanYcbcrSampler(format: format, context: context)
        else {
            return nil
        }

        let functions = context.functions
        let device = context.device
        self.freeDescriptorSets = freeDescriptorSets
        self.sampler = sampler
        self.context = context

        var binding = VkDescriptorSetLayoutBinding()
        binding.binding = 0
        binding.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
        binding.stageFlags = VkShaderStageFlags(VK_SHADER_STAGE_FRAGMENT_BIT.rawValue)

        let immutableSamplers: [VulkanNullable<VkSampler>] = [sampler.sampler]
        var setLayout: VulkanNullable<VkDescriptorSetLayout> = VK_NULL_HANDLE
        let setLayoutResult = VulkanCoreCreateImmutableSamplerSetLayout(
            functions.vkCreateDescriptorSetLayout,
            device,
            binding,
            immutableSamplers.span,
            &setLayout
        )

        guard setLayoutResult == VK_SUCCESS, let setLayout = nonNull(setLayout) else {
            sampler.destroy()
            return nil
        }

        self.setLayout = setLayout

        let setLayouts: [VulkanNullable<VkDescriptorSetLayout>] = [setLayout]
        let cropRange = VkPushConstantRange(
            stageFlags: VkShaderStageFlags(VK_SHADER_STAGE_VERTEX_BIT.rawValue),
            offset: 0,
            size: UInt32(MemoryLayout<SIMD4<Float>>.size)
        )

        let pushConstants = [cropRange]
        var pipelineLayout: VulkanNullable<VkPipelineLayout> = VK_NULL_HANDLE
        let pipelineLayoutResult = VulkanCoreCreatePipelineLayout(
            functions.vkCreatePipelineLayout,
            device,
            setLayouts.span,
            pushConstants.span,
            &pipelineLayout
        )

        guard pipelineLayoutResult == VK_SUCCESS, let pipelineLayout = nonNull(pipelineLayout) else {
            functions.vkDestroyDescriptorSetLayout(device, setLayout, nil)
            sampler.destroy()
            return nil
        }

        self.pipelineLayout = pipelineLayout

        // An immutable YCbCr sampler may take one descriptor per plane.
        let poolSize = VkDescriptorPoolSize(
            type: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            descriptorCount: Self.setsInPool * 3
        )

        let poolSizes = [poolSize]
        let poolFlags = VkDescriptorPoolCreateFlags(VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT.rawValue)
        var descriptorPool: VulkanNullable<VkDescriptorPool> = VK_NULL_HANDLE
        let poolResult = VulkanCoreCreateDescriptorPool(
            functions.vkCreateDescriptorPool,
            device,
            poolFlags,
            Self.setsInPool,
            poolSizes.span,
            &descriptorPool
        )

        guard
            poolResult == VK_SUCCESS,
            let descriptorPool = nonNull(descriptorPool),
            let pipeline = Self.makePipeline(layout: pipelineLayout, renderPass: renderPass, context: context)
        else {
            functions.vkDestroyPipelineLayout(device, pipelineLayout, nil)
            functions.vkDestroyDescriptorSetLayout(device, setLayout, nil)
            sampler.destroy()
            return nil
        }

        self.descriptorPool = descriptorPool
        self.pipeline = pipeline
    }

    /// Destroys the converter's Vulkan objects. Call it once nothing it recorded is in flight.
    func destroy() {
        let functions = context.functions
        let device = context.device
        functions.vkDestroyPipeline(device, pipeline, nil)
        functions.vkDestroyDescriptorPool(device, descriptorPool, nil)
        functions.vkDestroyPipelineLayout(device, pipelineLayout, nil)
        functions.vkDestroyDescriptorSetLayout(device, setLayout, nil)
        sampler.destroy()
    }
}
#endif
