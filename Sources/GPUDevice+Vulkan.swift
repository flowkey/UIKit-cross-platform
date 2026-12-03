#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

/// The renderer's device on Vulkan: textures, uploads and frames into an Android window's swapchain.
@MainActor
final class VulkanGPUDevice: GPUDevice {
    let context: VulkanContext
    let retirement: VulkanRetirement
    let maxTextureSize: Int

    let descriptorSetLayout: VkDescriptorSetLayout
    let pipelineLayout: VkPipelineLayout
    let linearSampler: VkSampler
    let trilinearSampler: VkSampler
    let shaderModules: (vertex: VkShaderModule, fragment: VkShaderModule)

    /// Render passes and their pipelines by color format.
    ///
    /// Each pass clears, draws, and leaves the target ready for sampling. Presenting passes leave it ready for
    /// presenting instead.
    var renderPasses: [VkFormat: (pass: VkRenderPass, pipeline: VkPipeline)] = [:]
    var presentingRenderPasses: [VkFormat: (pass: VkRenderPass, pipeline: VkPipeline)] = [:]
    /// Bound where a batch has no texture or mask.
    let emptyTexture: VulkanTexture

    /// Uploads, layout changes and mipmap generation, recorded at the start of the next command buffer.
    var pendingCommands: [(VkCommandBuffer) -> Void] = []
    /// Staging buffers of the pending uploads, destroyed once the frame that copies them has finished.
    var pendingStaging: [VulkanBuffer] = []

    /// The frames in flight, the next one to draw first.
    var frames: [VulkanFrameResources] = []
    var screen: VulkanScreen?

    init?() {
        var options = VulkanContext.Options()
        options.surfaces = true

        guard let context = try? VulkanContext(options: options) else {
            return nil
        }

        let retirement = VulkanRetirement()
        let emptyTexture = VulkanTexture.make(
            context: context,
            retirement: retirement,
            width: 1,
            height: 1,
            format: .rgba8,
            mipLevelCount: 1,
            isRenderTarget: false
        )

        guard let emptyTexture else {
            return nil
        }

        self.context = context
        self.retirement = retirement
        self.emptyTexture = emptyTexture
        let functions = context.functions
        let device = context.device

        var properties = VkPhysicalDeviceProperties()
        context.instanceFunctions.vkGetPhysicalDeviceProperties(context.physicalDevice, &properties)
        maxTextureSize = Int(clamping: properties.limits.maxImageDimension2D)

        let bindings = (0 ..< UInt32(2)).map { binding in
            var layoutBinding = VkDescriptorSetLayoutBinding()
            layoutBinding.binding = binding
            layoutBinding.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            layoutBinding.descriptorCount = 1
            layoutBinding.stageFlags = VkShaderStageFlags(VK_SHADER_STAGE_FRAGMENT_BIT.rawValue)

            return layoutBinding
        }

        var setLayout: VulkanNullable<VkDescriptorSetLayout> = VK_NULL_HANDLE
        let setLayoutResult = VulkanCoreCreateDescriptorSetLayout(
            functions.vkCreateDescriptorSetLayout,
            device,
            bindings.span,
            &setLayout
        )

        guard setLayoutResult == VK_SUCCESS, let setLayout = nonNull(setLayout) else {
            return nil
        }

        descriptorSetLayout = setLayout

        // The quarter turns of the target, `Target` in the layer shader.
        let pushConstantStages = VK_SHADER_STAGE_VERTEX_BIT.rawValue | VK_SHADER_STAGE_FRAGMENT_BIT.rawValue
        let pushConstants = [
            VkPushConstantRange(
                stageFlags: VkShaderStageFlags(pushConstantStages),
                offset: 0,
                size: UInt32(MemoryLayout<UInt32>.size)
            )
        ]

        let setLayouts: [VulkanNullable<VkDescriptorSetLayout>] = [setLayout]
        var pipelineLayout: VulkanNullable<VkPipelineLayout> = VK_NULL_HANDLE
        let pipelineLayoutResult = VulkanCoreCreatePipelineLayout(
            functions.vkCreatePipelineLayout,
            device,
            setLayouts.span,
            pushConstants.span,
            &pipelineLayout
        )

        guard pipelineLayoutResult == VK_SUCCESS, let pipelineLayout = nonNull(pipelineLayout) else {
            return nil
        }

        self.pipelineLayout = pipelineLayout

        func sampler(mipmapped: Bool) -> VkSampler? {
            var samplerInfo = VkSamplerCreateInfo()
            samplerInfo.sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO
            samplerInfo.magFilter = VK_FILTER_LINEAR
            samplerInfo.minFilter = VK_FILTER_LINEAR
            samplerInfo.mipmapMode = VK_SAMPLER_MIPMAP_MODE_LINEAR
            samplerInfo.addressModeU = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
            samplerInfo.addressModeV = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
            samplerInfo.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
            samplerInfo.maxLod = mipmapped ? 1000 : 0

            var sampler: VulkanNullable<VkSampler> = VK_NULL_HANDLE
            guard functions.vkCreateSampler(device, &samplerInfo, nil, &sampler) == VK_SUCCESS else {
                return nil
            }

            return nonNull(sampler)
        }

        guard let linearSampler = sampler(mipmapped: false), let trilinearSampler = sampler(mipmapped: true) else {
            return nil
        }

        self.linearSampler = linearSampler
        self.trilinearSampler = trilinearSampler

        func shaderModule(_ code: Span<UInt32>) -> VkShaderModule? {
            var module: VulkanNullable<VkShaderModule> = VK_NULL_HANDLE
            let result = VulkanCoreCreateShaderModule(functions.vkCreateShaderModule, device, code, &module)
            return result == VK_SUCCESS ? nonNull(module) : nil
        }

        guard
            let vertex = shaderModule(VulkanLayerShaders.vertex.span),
            let fragment = shaderModule(VulkanLayerShaders.fragment.span)
        else {
            return nil
        }

        shaderModules = (vertex, fragment)

        for _ in 0 ..< VulkanFrameResources.framesInFlight {
            guard let frame = VulkanFrameResources(context: context) else {
                return nil
            }

            frames.append(frame)
        }

        // Opaque white, so an untextured batch samples 1 and keeps its color.
        withUnsafeBytes(of: UInt32.max) {
            replacePixels(of: emptyTexture, with: $0, bytesPerRow: 4)
        }
    }
}
#endif
