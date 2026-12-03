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

    private let context: VulkanContext
    private let setLayout: VkDescriptorSetLayout
    private let pipelineLayout: VkPipelineLayout
    private let descriptorPool: VkDescriptorPool
    private let freeDescriptorSets: PFN_vkFreeDescriptorSets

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

        let extent = VkExtent2D(width: UInt32(target.width), height: UInt32(target.height))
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

    private static func makePipeline(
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

/// A decoder buffer wrapped for sampling once, and drawn from each time the decoder hands the buffer out again.
///
/// It holds a reference to the buffer, so no other buffer can take its address while it is kept.
final class VulkanVideoFrameImage: @unchecked Sendable {
    let image: VulkanHardwareBufferImage
    let format: VulkanHardwareBufferFormat
    private let buffer: OpaquePointer
    private let retirement: VulkanRetirement

    init(
        image: VulkanHardwareBufferImage,
        buffer: OpaquePointer,
        format: VulkanHardwareBufferFormat,
        retirement: VulkanRetirement
    ) {
        AHardwareBuffer_acquire(buffer)
        self.image = image
        self.buffer = buffer
        self.format = format
        self.retirement = retirement
    }

    deinit {
        let image = image
        nonisolated(unsafe) let buffer = buffer

        retirement.retire {
            image.destroy()
            AHardwareBuffer_release(buffer)
        }
    }
}

extension VulkanGPUDevice {
    /// The matrix coefficients of a MediaCodec color standard, as `ColorAspects::MatrixCoeffs`.
    ///
    /// The coefficients are:
    /// - 1: BT.709
    /// - 2: BT.470 M
    /// - 3: BT.601
    /// - 4: SMPTE 240M
    /// - 5: BT.2020
    /// - 6: BT.2020 constant luminance
    ///
    /// The standard is decoded as the platform's `ColorUtils` encodes it. Values up to 10 come from a table. From 64,
    /// primaries and coefficients are packed together. From 0x10000 they are vendor values.
    static func matrixCoefficients(ofStandard standard: Int) -> Int? {
        let table = [0, 1, 3, 1, 3, 4, 5, 6, 2, 5, 3]
        let extendedStart = 64
        let primariesCount = 7
        let coefficientsCount = 7
        let extendedEnd = extendedStart + primariesCount * coefficientsCount
        let vendorStart = 0x10000
        let vendorEnd = vendorStart + 0x100 * 0x100

        switch standard {
        case 0 ..< table.count: return table[standard]
        case extendedStart ..< extendedEnd: return (standard - extendedStart) / primariesCount
        case vendorStart ..< vendorEnd: return (standard - vendorStart) / 0x100
        default: return nil
        }
    }

    /// Draws the decoded frame in `buffer` into `target` before the next frame's drawing.
    ///
    /// - `buffer` is an `AHardwareBuffer *` of `width` x `height` pixels.
    /// - `crop`, in texture coordinates, is the picture.
    /// - `color` is the decoder's color signaling.
    /// - `wrappedBuffers` keeps each buffer's wrapping for the next time the decoder hands it out.
    /// - `release` runs once the GPU is done with the buffer.
    ///
    /// Returns false when the device cannot sample the buffer. `release` has then not been taken.
    func drawVideoFrame(
        _ buffer: OpaquePointer,
        width: Int,
        height: Int,
        crop: SIMD4<Float>,
        color: MediaPlayback.VideoColor,
        into target: VulkanTexture,
        wrappedBuffers: inout [OpaquePointer: VulkanVideoFrameImage],
        release: @escaping @Sendable () -> Void
    ) -> Bool {
        guard
            var properties = VulkanHardwareBufferProperties(of: buffer, context: context),
            let renderPass = renderPass(for: target.vulkanFormat, presenting: false)?.pass
        else {
            return false
        }

        if properties.format.format == VK_FORMAT_UNDEFINED, properties.format.externalFormat == 0 {
            // The emulator's driver takes a buffer's external format from the DRM fourcc its gralloc records.
            // That gralloc leaves it empty for YV12 buffers, which a software decoder outputs. The YV12 fourcc imports
            // them with the planes read in YUV order, so Cb and Cr are swapped back.
            var description = AHardwareBuffer_Desc()
            AHardwareBuffer_describe(buffer, &description)

            let yv12: UInt32 = 0x3231_5659
            guard description.format == yv12 else {
                return false
            }

            properties.format.externalFormat = UInt64(yv12)
            properties.format.swizzle = [
                VK_COMPONENT_SWIZZLE_B.rawValue,
                VK_COMPONENT_SWIZZLE_IDENTITY.rawValue,
                VK_COMPONENT_SWIZZLE_R.rawValue,
                VK_COMPONENT_SWIZZLE_IDENTITY.rawValue,
            ]
        }

        // The decoder's signaling wins over the driver's suggestion.
        // Some drivers suggest a conversion without knowing the stream.
        // Unsignaled video is limited range, BT.709 from HD up and BT.601 below.
        let fullRange = 1
        let isFullRange = color.range == fullRange
        properties.format.range = isFullRange ? VK_SAMPLER_YCBCR_RANGE_ITU_FULL : VK_SAMPLER_YCBCR_RANGE_ITU_NARROW

        let isHD = Int(crop.w * Float(height)) >= 720
        let bt709 = VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_709
        let bt601 = VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_601
        properties.format.model = switch color.standard.flatMap(Self.matrixCoefficients(ofStandard:)) {
        // BT.709, and SMPTE 240M, which Vulkan lacks.
        case 1, 4: bt709
        // BT.470 M, which BT.601 nearly equals, and BT.601.
        case 2, 3: bt601
        case 5, 6: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_2020
        default: isHD ? bt709 : bt601
        }

        guard let converter = videoConverter(for: properties.format, renderPass: renderPass) else {
            return false
        }

        if target.framebuffer == nil {
            target.framebuffer = makeFramebuffer(
                view: target.view,
                renderPass: renderPass,
                width: UInt32(target.width),
                height: UInt32(target.height)
            )
        }

        guard let framebuffer = target.framebuffer else {
            return false
        }

        let frameImage: VulkanVideoFrameImage
        if let wrapped = wrappedBuffers[buffer], wrapped.format == properties.format {
            frameImage = wrapped
        } else {
            let image = VulkanHardwareBufferImage(
                buffer: buffer,
                width: width,
                height: height,
                properties: properties,
                sampler: converter.sampler,
                context: context
            )

            guard let image else {
                return false
            }

            // A decoder cycles a few dozen buffers. More than this means it has made others, and the old ones go.
            if wrappedBuffers.count >= 64 {
                wrappedBuffers.removeAll()
            }

            frameImage = VulkanVideoFrameImage(
                image: image,
                buffer: buffer,
                format: properties.format,
                retirement: retirement
            )

            wrappedBuffers[buffer] = frameImage
        }

        pendingCommands.append { [retirement] commandBuffer in
            let freeDescriptorSet = converter.record(
                frameImage.image,
                crop: crop,
                into: target,
                renderPass: renderPass,
                framebuffer: framebuffer,
                commandBuffer: commandBuffer
            )

            retirement.retire {
                freeDescriptorSet?()
                withExtendedLifetime(frameImage) {}
                release()
            }
        }

        return true
    }

    /// The converter for `format`, made and kept on first use. Nil when the device cannot make one.
    private func videoConverter(
        for format: VulkanHardwareBufferFormat,
        renderPass: VkRenderPass
    ) -> VulkanVideoConverter? {
        if let converter = videoConverters.first(where: { $0.sampler.format == format }) {
            return converter
        }

        guard let converter = VulkanVideoConverter(format: format, renderPass: renderPass, context: context) else {
            return nil
        }

        videoConverters.append(converter)
        return converter
    }
}
#endif
