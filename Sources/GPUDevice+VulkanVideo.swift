#if os(Android)
import CVulkan
import VulkanCore

/// Draws decoded video frames, hardware buffers in a decoder's YCbCr format, into textures as opaque RGB: the format's
/// conversion is an immutable sampler, so each format has its own descriptor set layout and pipeline.
final class VulkanVideoConverter {
    let sampler: VulkanYcbcrSampler
    private let context: VulkanContext
    private let setLayout: VkDescriptorSetLayout
    private let pipelineLayout: VkPipelineLayout
    let pipeline: VkPipeline
    private let descriptorPool: VkDescriptorPool
    private let freeDescriptorSets: PFN_vkFreeDescriptorSets
    private static let setsInPool: UInt32 = 16

    init?(format: VulkanHardwareBufferFormat, renderPass: VkRenderPass, context: VulkanContext) {
        guard let freeDescriptorSets = VulkanLoader.deviceFunction(
            context.instanceFunctions.vkGetDeviceProcAddr, context.device, "vkFreeDescriptorSets", as: PFN_vkFreeDescriptorSets.self),
            let sampler = VulkanYcbcrSampler(format: format, context: context) else { return nil }
        let functions = context.functions, device = context.device
        self.freeDescriptorSets = freeDescriptorSets
        self.sampler = sampler
        self.context = context

        var immutableSampler: VulkanNullable<VkSampler> = sampler.sampler
        var setLayout: VulkanNullable<VkDescriptorSetLayout> = VK_NULL_HANDLE
        let setLayoutResult = withUnsafePointer(to: &immutableSampler) { samplerPointer in
            var binding = VkDescriptorSetLayoutBinding()
            binding.binding = 0
            binding.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            binding.descriptorCount = 1
            binding.stageFlags = VkShaderStageFlags(VK_SHADER_STAGE_FRAGMENT_BIT.rawValue)
            binding.pImmutableSamplers = samplerPointer
            return withUnsafePointer(to: &binding) { bindingPointer in
                var info = VkDescriptorSetLayoutCreateInfo()
                info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO
                info.bindingCount = 1
                info.pBindings = bindingPointer
                return functions.vkCreateDescriptorSetLayout(device, &info, nil, &setLayout)
            }
        }
        guard setLayoutResult == VK_SUCCESS, let setLayout = nonNull(setLayout) else {
            sampler.destroy()
            return nil
        }
        self.setLayout = setLayout

        var layoutPointer: VulkanNullable<VkDescriptorSetLayout> = setLayout
        var pushConstants = VkPushConstantRange(
            stageFlags: VkShaderStageFlags(VK_SHADER_STAGE_VERTEX_BIT.rawValue), offset: 0, size: UInt32(MemoryLayout<SIMD4<Float>>.size))
        var pipelineLayout: VulkanNullable<VkPipelineLayout> = VK_NULL_HANDLE
        let pipelineLayoutResult = withUnsafePointer(to: &layoutPointer) { setLayoutPointer in
            withUnsafePointer(to: &pushConstants) { pushConstantPointer in
                var info = VkPipelineLayoutCreateInfo()
                info.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
                info.setLayoutCount = 1
                info.pSetLayouts = setLayoutPointer
                info.pushConstantRangeCount = 1
                info.pPushConstantRanges = pushConstantPointer
                return functions.vkCreatePipelineLayout(device, &info, nil, &pipelineLayout)
            }
        }
        guard pipelineLayoutResult == VK_SUCCESS, let pipelineLayout = nonNull(pipelineLayout) else {
            functions.vkDestroyDescriptorSetLayout(device, setLayout, nil)
            sampler.destroy()
            return nil
        }
        self.pipelineLayout = pipelineLayout

        // Immutable YCbCr samplers may take several descriptors each (one per plane).
        var poolSize = VkDescriptorPoolSize(type: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, descriptorCount: Self.setsInPool * 3)
        var descriptorPool: VulkanNullable<VkDescriptorPool> = VK_NULL_HANDLE
        let poolResult = withUnsafePointer(to: &poolSize) { sizePointer in
            var info = VkDescriptorPoolCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO
            info.flags = VkDescriptorPoolCreateFlags(VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT.rawValue)
            info.maxSets = Self.setsInPool
            info.poolSizeCount = 1
            info.pPoolSizes = sizePointer
            return functions.vkCreateDescriptorPool(device, &info, nil, &descriptorPool)
        }
        guard poolResult == VK_SUCCESS, let descriptorPool = nonNull(descriptorPool),
              let pipeline = Self.makePipeline(layout: pipelineLayout, renderPass: renderPass, context: context) else {
            functions.vkDestroyPipelineLayout(device, pipelineLayout, nil)
            functions.vkDestroyDescriptorSetLayout(device, setLayout, nil)
            sampler.destroy()
            return nil
        }
        self.descriptorPool = descriptorPool
        self.pipeline = pipeline
    }

    /// Records drawing `image` (its `crop` in texture coordinates: origin and size) over all of `target`, whose framebuffer
    /// is for `renderPass`; the descriptor set it allocates is freed by the returned closure, once the GPU is done.
    func record(
        _ image: VulkanHardwareBufferImage, crop: SIMD4<Float>, into target: VulkanTexture, renderPass: VkRenderPass,
        framebuffer: VkFramebuffer, commandBuffer: VkCommandBuffer
    ) -> (@Sendable () -> Void)? {
        let functions = context.functions, device = context.device
        var layoutPointer: VulkanNullable<VkDescriptorSetLayout> = setLayout
        var set: VulkanNullable<VkDescriptorSet> = VK_NULL_HANDLE
        let allocated = withUnsafePointer(to: &layoutPointer) { pointer in
            var info = VkDescriptorSetAllocateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO
            info.descriptorPool = descriptorPool
            info.descriptorSetCount = 1
            info.pSetLayouts = pointer
            return functions.vkAllocateDescriptorSets(device, &info, &set)
        }
        guard allocated == VK_SUCCESS, let set = nonNull(set) else { return nil }
        var imageInfo = VkDescriptorImageInfo(sampler: VK_NULL_HANDLE, imageView: image.view, imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        withUnsafePointer(to: &imageInfo) { imagePointer in
            var write = VkWriteDescriptorSet()
            write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
            write.dstSet = set
            write.dstBinding = 0
            write.descriptorCount = 1
            write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            write.pImageInfo = imagePointer
            functions.vkUpdateDescriptorSets(device, 1, &write, 0, nil)
        }

        image.acquireBarrier(in: commandBuffer)
        var clear = VkClearValue()
        clear.color = VkClearColorValue(float32: (0, 0, 0, 1))
        let area = VkRect2D(offset: VkOffset2D(x: 0, y: 0), extent: VkExtent2D(width: UInt32(target.width), height: UInt32(target.height)))
        withUnsafePointer(to: &clear) { clearPointer in
            var begin = VkRenderPassBeginInfo()
            begin.sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO
            begin.renderPass = renderPass
            begin.framebuffer = framebuffer
            begin.renderArea = area
            begin.clearValueCount = 1
            begin.pClearValues = clearPointer
            functions.vkCmdBeginRenderPass(commandBuffer, &begin, VK_SUBPASS_CONTENTS_INLINE)
        }
        functions.vkCmdBindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline)
        var setPointer: VulkanNullable<VkDescriptorSet> = set
        functions.vkCmdBindDescriptorSets(commandBuffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout, 0, 1, &setPointer, 0, nil)
        var cropConstants = crop
        functions.vkCmdPushConstants(
            commandBuffer, pipelineLayout, VkShaderStageFlags(VK_SHADER_STAGE_VERTEX_BIT.rawValue), 0,
            UInt32(MemoryLayout<SIMD4<Float>>.size), &cropConstants)
        var viewport = VkViewport(x: 0, y: 0, width: Float(target.width), height: Float(target.height), minDepth: 0, maxDepth: 1)
        functions.vkCmdSetViewport(commandBuffer, 0, 1, &viewport)
        var scissor = area
        functions.vkCmdSetScissor(commandBuffer, 0, 1, &scissor)
        functions.vkCmdDraw(commandBuffer, 3, 1, 0, 0)
        functions.vkCmdEndRenderPass(commandBuffer)
        target.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL

        let descriptorPool = descriptorPool, freeDescriptorSets = freeDescriptorSets
        return {
            var freed: VulkanNullable<VkDescriptorSet> = set
            _ = freeDescriptorSets(device, descriptorPool, 1, &freed)
        }
    }

    /// Once nothing it recorded is in flight.
    func destroy() {
        let functions = context.functions, device = context.device
        functions.vkDestroyPipeline(device, pipeline, nil)
        functions.vkDestroyDescriptorPool(device, descriptorPool, nil)
        functions.vkDestroyPipelineLayout(device, pipelineLayout, nil)
        functions.vkDestroyDescriptorSetLayout(device, setLayout, nil)
        sampler.destroy()
    }

    private static func makePipeline(layout: VkPipelineLayout, renderPass: VkRenderPass, context: VulkanContext) -> VkPipeline? {
        let functions = context.functions, device = context.device
        func shaderModule(_ code: [UInt32]) -> VkShaderModule? {
            code.withUnsafeBufferPointer { buffer in
                var info = VkShaderModuleCreateInfo()
                info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
                info.codeSize = buffer.count * 4
                info.pCode = buffer.baseAddress
                var module: VulkanNullable<VkShaderModule> = VK_NULL_HANDLE
                return functions.vkCreateShaderModule(device, &info, nil, &module) == VK_SUCCESS ? nonNull(module) : nil
            }
        }
        guard let vertex = shaderModule(VulkanVideoShaders.vertex) else { return nil }
        defer { functions.vkDestroyShaderModule(device, vertex, nil) }
        guard let fragment = shaderModule(VulkanVideoShaders.fragment) else { return nil }
        defer { functions.vkDestroyShaderModule(device, fragment, nil) }

        let entry = VulkanLoader.cString("main")
        var stages = [
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, pNext: nil, flags: 0, stage: VK_SHADER_STAGE_VERTEX_BIT,
                module: vertex, pName: entry, pSpecializationInfo: nil),
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, pNext: nil, flags: 0, stage: VK_SHADER_STAGE_FRAGMENT_BIT,
                module: fragment, pName: entry, pSpecializationInfo: nil),
        ]
        var vertexInput = VkPipelineVertexInputStateCreateInfo()
        vertexInput.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO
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
        var blend = VkPipelineColorBlendAttachmentState()
        blend.colorWriteMask = VkColorComponentFlags(0xF)
        var dynamicStates = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
        var pipeline: VulkanNullable<VkPipeline> = VK_NULL_HANDLE
        let result = withUnsafePointer(to: &blend) { blendPointer in
            dynamicStates.withUnsafeMutableBufferPointer { dynamicBuffer in
                stages.withUnsafeMutableBufferPointer { stageBuffer in
                    var colourBlend = VkPipelineColorBlendStateCreateInfo()
                    colourBlend.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO
                    colourBlend.attachmentCount = 1
                    colourBlend.pAttachments = blendPointer
                    var dynamic = VkPipelineDynamicStateCreateInfo()
                    dynamic.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO
                    dynamic.dynamicStateCount = UInt32(dynamicBuffer.count)
                    dynamic.pDynamicStates = UnsafePointer(dynamicBuffer.baseAddress)
                    var info = VkGraphicsPipelineCreateInfo()
                    info.sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO
                    info.stageCount = UInt32(stageBuffer.count)
                    info.pStages = UnsafePointer(stageBuffer.baseAddress)
                    info.layout = layout
                    info.renderPass = renderPass
                    return withUnsafePointer(to: &vertexInput) { info.pVertexInputState = $0
                        return withUnsafePointer(to: &inputAssembly) { info.pInputAssemblyState = $0
                            return withUnsafePointer(to: &viewportState) { info.pViewportState = $0
                                return withUnsafePointer(to: &rasterization) { info.pRasterizationState = $0
                                    return withUnsafePointer(to: &multisample) { info.pMultisampleState = $0
                                        return withUnsafePointer(to: &colourBlend) { info.pColorBlendState = $0
                                            return withUnsafePointer(to: &dynamic) { info.pDynamicState = $0
                                                return functions.vkCreateGraphicsPipelines(device, context.pipelineCache, 1, &info, nil, &pipeline)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return result == VK_SUCCESS ? nonNull(pipeline) : nil
    }
}

extension VulkanGPUDevice {
    /// Draws the decoded frame in `buffer` (an `AHardwareBuffer *` of `width` x `height` pixels, of which `crop` in texture
    /// coordinates is the picture) into `target` before the next frame's drawing. `release` runs once the GPU is done with
    /// the buffer. False when the device cannot sample it, and then `release` has not been taken.
    func drawVideoFrame(
        _ buffer: OpaquePointer, width: Int, height: Int, crop: SIMD4<Float>, into target: VulkanTexture,
        release: @escaping @Sendable () -> Void
    ) -> Bool {
        guard let properties = VulkanHardwareBufferProperties(of: buffer, context: context),
              let renderPass = renderPass(for: target.vulkanFormat, presenting: false)?.pass else { return false }
        let converter: VulkanVideoConverter
        if let existing = videoConverters.first(where: { $0.sampler.format == properties.format }) {
            converter = existing
        } else {
            guard let made = VulkanVideoConverter(format: properties.format, renderPass: renderPass, context: context) else { return false }
            converter = made
            videoConverters.append(made)
        }
        guard let image = VulkanHardwareBufferImage(
            buffer: buffer, width: width, height: height, properties: properties, sampler: converter.sampler, context: context)
        else { return false }
        if target.framebuffer == nil {
            target.framebuffer = makeFramebuffer(view: target.view, renderPass: renderPass, width: UInt32(target.width), height: UInt32(target.height))
        }
        guard let framebuffer = target.framebuffer else {
            image.destroy()
            return false
        }
        pendingCommands.append { [retirement] commandBuffer in
            let freeDescriptorSet = converter.record(
                image, crop: crop, into: target, renderPass: renderPass, framebuffer: framebuffer, commandBuffer: commandBuffer)
            retirement.retire {
                freeDescriptorSet?()
                image.destroy()
                release()
            }
        }
        return true
    }
}
#endif
