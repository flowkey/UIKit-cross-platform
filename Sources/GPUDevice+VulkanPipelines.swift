#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

extension VulkanGPUDevice {
    /// The render pass drawing into `format`, cleared first.
    ///
    /// Presenting passes end ready for the swapchain, the others ready for sampling.
    func renderPass(for format: VkFormat, presenting: Bool) -> (pass: VkRenderPass, pipeline: VkPipeline)? {
        if let existing = presenting ? presentingRenderPasses[format] : renderPasses[format] {
            return existing
        }

        let functions = context.functions
        let device = context.device

        var attachment = VkAttachmentDescription()
        attachment.format = format
        attachment.samples = VK_SAMPLE_COUNT_1_BIT
        attachment.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR
        attachment.storeOp = VK_ATTACHMENT_STORE_OP_STORE
        attachment.stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE
        attachment.stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE
        attachment.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        attachment.finalLayout = presenting ? VK_IMAGE_LAYOUT_PRESENT_SRC_KHR : VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL

        let colorReferences = [VkAttachmentReference(attachment: 0, layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)]

        // Earlier passes' writes and the previous use of the attachment come first.
        // The earlier passes include offscreen textures this pass samples.
        let colorOutput = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT.rawValue
        let colorWrite = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT.rawValue

        var dependency = VkSubpassDependency()
        dependency.srcSubpass = VK_SUBPASS_EXTERNAL
        dependency.dstSubpass = 0
        dependency.srcStageMask = VkPipelineStageFlags(colorOutput | VK_PIPELINE_STAGE_TRANSFER_BIT.rawValue)
        dependency.dstStageMask = VkPipelineStageFlags(colorOutput | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT.rawValue)
        dependency.srcAccessMask = VkAccessFlags(colorWrite | VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
        dependency.dstAccessMask = VkAccessFlags(colorWrite | VK_ACCESS_SHADER_READ_BIT.rawValue)

        let attachments = [attachment]
        let dependencies = [dependency]
        var pass: VulkanNullable<VkRenderPass> = VK_NULL_HANDLE
        let passResult = VulkanCoreCreateRenderPass(
            functions.vkCreateRenderPass,
            device,
            attachments.span,
            colorReferences.span,
            dependencies.span,
            &pass
        )

        guard passResult == VK_SUCCESS, let pass = nonNull(pass), let pipeline = makePipeline(for: pass) else {
            return nil
        }

        if presenting {
            presentingRenderPasses[format] = (pass, pipeline)
        } else {
            renderPasses[format] = (pass, pipeline)
        }

        return (pass, pipeline)
    }

    private func makePipeline(for renderPass: VkRenderPass) -> VkPipeline? {
        let functions = context.functions
        let entryPoint = VulkanLoader.cString("main")
        let stages = [
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                pNext: nil,
                flags: 0,
                stage: VK_SHADER_STAGE_VERTEX_BIT,
                module: shaderModules.vertex,
                pName: entryPoint,
                pSpecializationInfo: nil
            ),
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                pNext: nil,
                flags: 0,
                stage: VK_SHADER_STAGE_FRAGMENT_BIT,
                module: shaderModules.fragment,
                pName: entryPoint,
                pSpecializationInfo: nil
            ),
        ]

        let vertexBinding = VkVertexInputBindingDescription(
            binding: 0,
            stride: UInt32(GPUVertex.stride),
            inputRate: VK_VERTEX_INPUT_RATE_VERTEX
        )

        let bindings = [vertexBinding]
        let attributes = (0 ..< 6).map {
            VkVertexInputAttributeDescription(
                location: UInt32($0),
                binding: 0,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: UInt32($0 * 16)
            )
        }

        var inputAssembly = VkPipelineInputAssemblyStateCreateInfo()
        inputAssembly.sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO
        inputAssembly.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST

        var viewportState = VkPipelineViewportStateCreateInfo()
        viewportState.sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO
        viewportState.viewportCount = 1
        viewportState.scissorCount = 1

        var rasterization = VkPipelineRasterizationStateCreateInfo()
        rasterization.sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO
        rasterization.polygonMode = VK_POLYGON_MODE_FILL
        rasterization.cullMode = VkCullModeFlags(VK_CULL_MODE_NONE.rawValue)
        rasterization.lineWidth = 1

        var multisample = VkPipelineMultisampleStateCreateInfo()
        multisample.sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO
        multisample.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT

        // Premultiplied colors over what is there.
        var blendAttachment = VkPipelineColorBlendAttachmentState()
        blendAttachment.blendEnable = VkBool32(VK_TRUE)
        blendAttachment.srcColorBlendFactor = VK_BLEND_FACTOR_ONE
        blendAttachment.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        blendAttachment.colorBlendOp = VK_BLEND_OP_ADD
        blendAttachment.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE
        blendAttachment.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        blendAttachment.alphaBlendOp = VK_BLEND_OP_ADD
        blendAttachment.colorWriteMask = VkColorComponentFlags(0xF)

        let blendAttachments = [blendAttachment]
        let dynamicStates = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
        var pipeline: VulkanNullable<VkPipeline> = VK_NULL_HANDLE
        let result = VulkanCoreCreateGraphicsPipeline(
            functions.vkCreateGraphicsPipelines,
            context.device,
            context.pipelineCache,
            pipelineLayout,
            renderPass,
            stages.span,
            bindings.span,
            attributes.span,
            inputAssembly,
            viewportState,
            rasterization,
            multisample,
            blendAttachments.span,
            dynamicStates.span,
            &pipeline
        )

        return result == VK_SUCCESS ? nonNull(pipeline) : nil
    }
}
#endif
