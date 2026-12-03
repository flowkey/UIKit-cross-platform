#if os(Android)
import CVulkan
import VulkanCore
import CAndroidMedia

extension VulkanVideoConverter {
    static func makePipeline(
        layout: VkPipelineLayout,
        renderPass: VkRenderPass,
        context: VulkanContext
    ) -> VkPipeline? {
        let functions = context.functions
        let device = context.device

        func shaderModule(_ code: Span<UInt32>) -> VkShaderModule? {
            var module: VulkanNullable<VkShaderModule> = VK_NULL_HANDLE
            let result = VulkanCoreCreateShaderModule(functions.vkCreateShaderModule, device, code, &module)
            return result == VK_SUCCESS ? nonNull(module) : nil
        }

        guard let vertex = shaderModule(VulkanVideoShaders.vertex.span) else {
            return nil
        }

        defer { functions.vkDestroyShaderModule(device, vertex, nil) }

        guard let fragment = shaderModule(VulkanVideoShaders.fragment.span) else {
            return nil
        }

        defer { functions.vkDestroyShaderModule(device, fragment, nil) }

        let entryPoint = VulkanLoader.cString("main")
        let stages = [
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                pNext: nil,
                flags: 0,
                stage: VK_SHADER_STAGE_VERTEX_BIT,
                module: vertex,
                pName: entryPoint,
                pSpecializationInfo: nil
            ),
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                pNext: nil,
                flags: 0,
                stage: VK_SHADER_STAGE_FRAGMENT_BIT,
                module: fragment,
                pName: entryPoint,
                pSpecializationInfo: nil
            ),
        ]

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

        var blendAttachment = VkPipelineColorBlendAttachmentState()
        blendAttachment.colorWriteMask = VkColorComponentFlags(0xF)

        let blendAttachments = [blendAttachment]
        let dynamicStates = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
        let noBindings = [VkVertexInputBindingDescription]()
        let noAttributes = [VkVertexInputAttributeDescription]()
        var pipeline: VulkanNullable<VkPipeline> = VK_NULL_HANDLE
        let result = VulkanCoreCreateGraphicsPipeline(
            functions.vkCreateGraphicsPipelines,
            device,
            context.pipelineCache,
            layout,
            renderPass,
            stages.span,
            noBindings.span,
            noAttributes.span,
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
