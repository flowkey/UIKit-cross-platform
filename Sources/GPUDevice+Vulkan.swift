#if os(Android) || (os(macOS) && canImport(VulkanCore))
import CVulkan
import Synchronization
import VulkanCore

/// Vulkan objects whose last user went away, destroyed once the frames that may still use them have finished. Textures can
/// be released on any thread, so the list is behind a mutex.
final class VulkanRetirement: Sendable {
    private let pending = Mutex<[@Sendable () -> Void]>([])

    func retire(_ destroy: @escaping @Sendable () -> Void) {
        pending.withLock { $0.append(destroy) }
    }

    func takeAll() -> [@Sendable () -> Void] {
        pending.withLock { taken in
            defer { taken.removeAll() }
            return taken
        }
    }
}

final class VulkanTexture: GPUTexture, @unchecked Sendable {
    let context: VulkanContext
    let image: VkImage
    let view: VkImageView
    let allocation: VulkanMemory.Allocation
    let vulkanFormat: VkFormat
    let width: Int
    let height: Int
    let format: GPUTextureFormat
    let mipLevelCount: Int
    let isRenderTarget: Bool
    /// The layout every recorded command leaves the image in, as of the last recorded one.
    var layout = VK_IMAGE_LAYOUT_UNDEFINED
    /// For drawing into it with the offscreen render pass; made with the first pass into it.
    var framebuffer: VkFramebuffer?
    private let retirement: VulkanRetirement

    init(
        context: VulkanContext, image: VkImage, view: VkImageView, allocation: VulkanMemory.Allocation, vulkanFormat: VkFormat,
        width: Int, height: Int, format: GPUTextureFormat, mipLevelCount: Int, isRenderTarget: Bool, retirement: VulkanRetirement
    ) {
        self.context = context
        self.image = image
        self.view = view
        self.allocation = allocation
        self.vulkanFormat = vulkanFormat
        self.width = width
        self.height = height
        self.format = format
        self.mipLevelCount = mipLevelCount
        self.isRenderTarget = isRenderTarget
        self.retirement = retirement
    }

    deinit {
        let context = context, image = image, view = view, allocation = allocation, framebuffer = framebuffer
        retirement.retire {
            let functions = context.functions, device = context.device
            if let framebuffer { functions.vkDestroyFramebuffer(device, framebuffer, nil) }
            functions.vkDestroyImageView(device, view, nil)
            functions.vkDestroyImage(device, image, nil)
            VulkanMemory.free(allocation, device: device, functions: functions)
        }
    }
}

/// A buffer bound to its own memory, mapped when host visible.
struct VulkanBuffer {
    let buffer: VkBuffer
    let allocation: VulkanMemory.Allocation
    let mapped: UnsafeMutableRawPointer?
    let byteCount: Int

    static func make(context: VulkanContext, byteCount: Int, usage: VkBufferUsageFlagBits, memoryUse: VulkanMemory.Use) -> VulkanBuffer? {
        let functions = context.functions, device = context.device
        var info = VkBufferCreateInfo()
        info.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
        info.size = VkDeviceSize(max(byteCount, 4))
        info.usage = VkBufferUsageFlags(usage.rawValue)
        info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        var buffer: VulkanNullable<VkBuffer> = VK_NULL_HANDLE
        guard functions.vkCreateBuffer(device, &info, nil, &buffer) == VK_SUCCESS, let buffer = nonNull(buffer) else { return nil }
        var requirements = VkMemoryRequirements()
        functions.vkGetBufferMemoryRequirements(device, buffer, &requirements)
        guard let allocation = context.memory.allocate(requirements, for: memoryUse, device: device, functions: functions),
              functions.vkBindBufferMemory(device, buffer, allocation.memory, 0) == VK_SUCCESS else {
            functions.vkDestroyBuffer(device, buffer, nil)
            return nil
        }
        var mapped: UnsafeMutableRawPointer?
        if memoryUse != .geometry {
            guard functions.vkMapMemory(device, allocation.memory, 0, VkDeviceSize(VK_WHOLE_SIZE), 0, &mapped) == VK_SUCCESS else {
                functions.vkDestroyBuffer(device, buffer, nil)
                VulkanMemory.free(allocation, device: device, functions: functions)
                return nil
            }
        }
        return VulkanBuffer(buffer: buffer, allocation: allocation, mapped: mapped, byteCount: byteCount)
    }

    func destroy(context: VulkanContext) {
        context.functions.vkDestroyBuffer(context.device, buffer, nil)
        VulkanMemory.free(allocation, device: context.device, functions: context.functions)
    }
}

/// The renderer's device on Vulkan: textures, uploads and frames into an Android window's swapchain (or, on a Mac, a
/// `CAMetalLayer` through MoltenVK).
@MainActor
final class VulkanGPUDevice: GPUDevice {
    let context: VulkanContext
    let retirement = VulkanRetirement()
    let maxTextureSize: Int

    let descriptorSetLayout: VkDescriptorSetLayout
    let pipelineLayout: VkPipelineLayout
    let linearSampler: VkSampler
    let trilinearSampler: VkSampler
    private let shaderModules: (vertex: VkShaderModule, fragment: VkShaderModule)
    /// Render passes and their pipelines by colour format: clear, draw, then ready for sampling (offscreen) or presenting.
    var renderPasses: [VkFormat: (pass: VkRenderPass, pipeline: VkPipeline)] = [:]
    var presentingRenderPasses: [VkFormat: (pass: VkRenderPass, pipeline: VkPipeline)] = [:]
    /// Bound where a batch has no texture or mask.
    private(set) var emptyTexture: VulkanTexture!

    /// Uploads, layout changes and mipmap generation, recorded at the start of the next command buffer.
    var pendingCommands: [(VkCommandBuffer) -> Void] = []
    /// Staging buffers of the pending uploads, destroyed once the frame that copies them has finished.
    var pendingStaging: [VulkanBuffer] = []

    var frames: [VulkanFrameResources] = []
    var frameIndex = 0
    var screen: VulkanScreen?
    #if os(Android)
    /// Pipelines drawing decoded video, one per decoder format.
    var videoConverters: [VulkanVideoConverter] = []
    #endif

    init?() {
        var options = VulkanContext.Options()
        options.surfaces = true
        guard let context = try? VulkanContext(options: options) else { return nil }
        self.context = context
        let functions = context.functions, device = context.device

        var properties = VkPhysicalDeviceProperties()
        context.instanceFunctions.vkGetPhysicalDeviceProperties(context.physicalDevice, &properties)
        maxTextureSize = Int(properties.limits.maxImageDimension2D)

        var bindings = (0 ..< 2).map { binding in
            var layoutBinding = VkDescriptorSetLayoutBinding()
            layoutBinding.binding = UInt32(binding)
            layoutBinding.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            layoutBinding.descriptorCount = 1
            layoutBinding.stageFlags = VkShaderStageFlags(VK_SHADER_STAGE_FRAGMENT_BIT.rawValue)
            return layoutBinding
        }
        var setLayout: VulkanNullable<VkDescriptorSetLayout> = VK_NULL_HANDLE
        let setLayoutResult = bindings.withUnsafeMutableBufferPointer { buffer in
            var info = VkDescriptorSetLayoutCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO
            info.bindingCount = UInt32(buffer.count)
            info.pBindings = UnsafePointer(buffer.baseAddress)
            return functions.vkCreateDescriptorSetLayout(device, &info, nil, &setLayout)
        }
        guard setLayoutResult == VK_SUCCESS, let setLayout = nonNull(setLayout) else { return nil }
        descriptorSetLayout = setLayout

        var layoutPointer: VulkanNullable<VkDescriptorSetLayout> = setLayout
        var pipelineLayoutInfo = VkPipelineLayoutCreateInfo()
        pipelineLayoutInfo.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
        var madePipelineLayout: VulkanNullable<VkPipelineLayout> = VK_NULL_HANDLE
        // The quarter turns of the target, `Target` in the layer shader.
        var pushConstants = VkPushConstantRange(
            stageFlags: VkShaderStageFlags(VK_SHADER_STAGE_VERTEX_BIT.rawValue | VK_SHADER_STAGE_FRAGMENT_BIT.rawValue), offset: 0,
            size: UInt32(MemoryLayout<UInt32>.size))
        let pipelineLayoutResult = withUnsafePointer(to: &layoutPointer) { pointer in
            withUnsafePointer(to: &pushConstants) { pushConstantPointer in
                pipelineLayoutInfo.setLayoutCount = 1
                pipelineLayoutInfo.pSetLayouts = pointer
                pipelineLayoutInfo.pushConstantRangeCount = 1
                pipelineLayoutInfo.pPushConstantRanges = pushConstantPointer
                return functions.vkCreatePipelineLayout(device, &pipelineLayoutInfo, nil, &madePipelineLayout)
            }
        }
        guard pipelineLayoutResult == VK_SUCCESS, let madePipelineLayout = nonNull(madePipelineLayout) else { return nil }
        pipelineLayout = madePipelineLayout

        func sampler(mipmapped: Bool) -> VkSampler? {
            var info = VkSamplerCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO
            info.magFilter = VK_FILTER_LINEAR
            info.minFilter = VK_FILTER_LINEAR
            info.mipmapMode = VK_SAMPLER_MIPMAP_MODE_LINEAR
            info.addressModeU = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
            info.addressModeV = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
            info.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
            info.maxLod = mipmapped ? 1000 : 0
            var sampler: VulkanNullable<VkSampler> = VK_NULL_HANDLE
            guard functions.vkCreateSampler(device, &info, nil, &sampler) == VK_SUCCESS else { return nil }
            return nonNull(sampler)
        }
        guard let linearSampler = sampler(mipmapped: false), let trilinearSampler = sampler(mipmapped: true) else { return nil }
        self.linearSampler = linearSampler
        self.trilinearSampler = trilinearSampler

        func shaderModule(_ code: Span<UInt32>) -> VkShaderModule? {
            code.withUnsafeBufferPointer { buffer in
                var info = VkShaderModuleCreateInfo()
                info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
                info.codeSize = buffer.count * 4
                info.pCode = buffer.baseAddress
                var module: VulkanNullable<VkShaderModule> = VK_NULL_HANDLE
                guard functions.vkCreateShaderModule(device, &info, nil, &module) == VK_SUCCESS else { return nil }
                return nonNull(module)
            }
        }
        // The shaders are `InlineArray`s, new in macOS 26.
        guard #available(macOS 26, *),
              let vertex = shaderModule(VulkanLayerShaders.vertex.span), let fragment = shaderModule(VulkanLayerShaders.fragment.span)
        else { return nil }
        shaderModules = (vertex, fragment)

        for _ in 0 ..< VulkanFrameResources.framesInFlight {
            guard let frame = VulkanFrameResources(context: context) else { return nil }
            frames.append(frame)
        }

        let white: [UInt8] = [255, 255, 255, 255]
        guard let empty = white.withUnsafeBytes({
            makeTexture(width: 1, height: 1, format: .rgba8, mipmapped: false, isRenderTarget: false, pixels: $0, bytesPerRow: 4)
        }) as? VulkanTexture else { return nil }
        emptyTexture = empty
    }

    // MARK: Textures

    func makeTexture(
        width: Int, height: Int, format: GPUTextureFormat, mipmapped: Bool, isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?, bytesPerRow: Int
    ) -> GPUTexture? {
        guard width > 0, height > 0, width <= maxTextureSize, height <= maxTextureSize else { return nil }
        let functions = context.functions, device = context.device
        let vulkanFormat = Self.vulkanFormat(format)
        let mipLevelCount = mipmapped ? Int.bitWidth - max(width, height).leadingZeroBitCount : 1
        var info = VkImageCreateInfo()
        info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        info.imageType = VK_IMAGE_TYPE_2D
        info.format = vulkanFormat
        info.extent = VkExtent3D(width: UInt32(width), height: UInt32(height), depth: 1)
        info.mipLevels = UInt32(mipLevelCount)
        info.arrayLayers = 1
        info.samples = VK_SAMPLE_COUNT_1_BIT
        info.tiling = VK_IMAGE_TILING_OPTIMAL
        var usage = VK_IMAGE_USAGE_SAMPLED_BIT.rawValue | VK_IMAGE_USAGE_TRANSFER_DST_BIT.rawValue | VK_IMAGE_USAGE_TRANSFER_SRC_BIT.rawValue
        if isRenderTarget { usage |= VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue }
        info.usage = VkImageUsageFlags(usage)
        info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        var image: VulkanNullable<VkImage> = VK_NULL_HANDLE
        guard functions.vkCreateImage(device, &info, nil, &image) == VK_SUCCESS, let image = nonNull(image) else { return nil }
        var requirements = VkMemoryRequirements()
        functions.vkGetImageMemoryRequirements(device, image, &requirements)
        guard let allocation = context.memory.allocate(requirements, for: .geometry, device: device, functions: functions),
              functions.vkBindImageMemory(device, image, allocation.memory, 0) == VK_SUCCESS else {
            functions.vkDestroyImage(device, image, nil)
            return nil
        }
        var viewInfo = VkImageViewCreateInfo()
        viewInfo.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO
        viewInfo.image = image
        viewInfo.viewType = VK_IMAGE_VIEW_TYPE_2D
        viewInfo.format = vulkanFormat
        viewInfo.components = Self.swizzle(format)
        viewInfo.subresourceRange = VkImageSubresourceRange(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), baseMipLevel: 0, levelCount: UInt32(mipLevelCount),
            baseArrayLayer: 0, layerCount: 1)
        var view: VulkanNullable<VkImageView> = VK_NULL_HANDLE
        guard functions.vkCreateImageView(device, &viewInfo, nil, &view) == VK_SUCCESS, let view = nonNull(view) else {
            functions.vkDestroyImage(device, image, nil)
            VulkanMemory.free(allocation, device: device, functions: functions)
            return nil
        }
        let texture = VulkanTexture(
            context: context, image: image, view: view, allocation: allocation, vulkanFormat: vulkanFormat, width: width,
            height: height, format: format, mipLevelCount: mipLevelCount, isRenderTarget: isRenderTarget, retirement: retirement)
        if let pixels {
            replacePixels(of: texture, with: pixels, bytesPerRow: bytesPerRow)
        } else {
            pendingCommands.append { [unowned self] commandBuffer in
                transition(texture, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
            }
        }
        return texture
    }

    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int) {
        guard let texture = texture as? VulkanTexture else { return }
        let rowBytes = texture.width * texture.format.bytesPerPixel
        guard let staging = VulkanBuffer.make(
            context: context, byteCount: rowBytes * texture.height, usage: VK_BUFFER_USAGE_TRANSFER_SRC_BIT, memoryUse: .staging),
            let mapped = staging.mapped, let source = pixels.baseAddress else { return }
        for row in 0 ..< texture.height {
            (mapped + row * rowBytes).copyMemory(from: source + row * bytesPerRow, byteCount: rowBytes)
        }
        pendingStaging.append(staging)
        pendingCommands.append { [unowned self] commandBuffer in
            transition(texture, to: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, in: commandBuffer)
            var region = VkBufferImageCopy()
            region.imageSubresource = VkImageSubresourceLayers(
                aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
            region.imageExtent = VkExtent3D(width: UInt32(texture.width), height: UInt32(texture.height), depth: 1)
            context.functions.vkCmdCopyBufferToImage(
                commandBuffer, staging.buffer, texture.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region)
            finishLevels(of: texture, in: commandBuffer)
        }
    }

    func mipmappedCopy(of texture: GPUTexture) -> GPUTexture? {
        guard let source = texture as? VulkanTexture, let copy = makeTexture(
            width: source.width, height: source.height, format: source.format, mipmapped: true, isRenderTarget: false,
            pixels: nil, bytesPerRow: 0) as? VulkanTexture else { return nil }
        pendingCommands.append { [unowned self] commandBuffer in
            transition(source, to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, in: commandBuffer)
            transition(copy, to: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, in: commandBuffer)
            var region = VkImageCopy()
            let level = VkImageSubresourceLayers(
                aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
            region.srcSubresource = level
            region.dstSubresource = level
            region.extent = VkExtent3D(width: UInt32(source.width), height: UInt32(source.height), depth: 1)
            context.functions.vkCmdCopyImage(
                commandBuffer, source.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, copy.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1,
                &region)
            transition(source, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
            finishLevels(of: copy, in: commandBuffer)
        }
        return copy
    }

    /// From level 0 in `TRANSFER_DST_OPTIMAL`: generates the other levels by halving blits and leaves every level ready for sampling.
    private func finishLevels(of texture: VulkanTexture, in commandBuffer: VkCommandBuffer) {
        let functions = context.functions
        var width = Int32(texture.width), height = Int32(texture.height)
        for level in 1 ..< max(texture.mipLevelCount, 1) {
            barrier(texture, level: level - 1, from: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, in: commandBuffer)
            let nextWidth = max(width / 2, 1), nextHeight = max(height / 2, 1)
            var blit = VkImageBlit()
            blit.srcSubresource = VkImageSubresourceLayers(
                aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), mipLevel: UInt32(level - 1), baseArrayLayer: 0, layerCount: 1)
            blit.srcOffsets = (VkOffset3D(x: 0, y: 0, z: 0), VkOffset3D(x: width, y: height, z: 1))
            blit.dstSubresource = VkImageSubresourceLayers(
                aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), mipLevel: UInt32(level), baseArrayLayer: 0, layerCount: 1)
            blit.dstOffsets = (VkOffset3D(x: 0, y: 0, z: 0), VkOffset3D(x: nextWidth, y: nextHeight, z: 1))
            functions.vkCmdBlitImage(
                commandBuffer, texture.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, texture.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1,
                &blit, VK_FILTER_LINEAR)
            barrier(texture, level: level - 1, from: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
            width = nextWidth
            height = nextHeight
        }
        barrier(texture, level: texture.mipLevelCount - 1, from: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
        texture.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
    }

    /// Moves every level of `texture` to `layout`, after everything recorded before.
    func transition(_ texture: VulkanTexture, to layout: VkImageLayout, in commandBuffer: VkCommandBuffer) {
        guard texture.layout != layout else { return }
        barrier(texture, levels: 0 ..< texture.mipLevelCount, from: texture.layout, to: layout, in: commandBuffer)
        texture.layout = layout
    }

    private func barrier(_ texture: VulkanTexture, level: Int, from old: VkImageLayout, to new: VkImageLayout, in commandBuffer: VkCommandBuffer) {
        barrier(texture, levels: level ..< level + 1, from: old, to: new, in: commandBuffer)
    }

    /// A full barrier between all commands: these run a few times a frame at most, so precision buys nothing.
    private func barrier(
        _ texture: VulkanTexture, levels: Range<Int>, from old: VkImageLayout, to new: VkImageLayout, in commandBuffer: VkCommandBuffer
    ) {
        var barrier = VkImageMemoryBarrier()
        barrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
        barrier.srcAccessMask = VkAccessFlags(VK_ACCESS_MEMORY_WRITE_BIT.rawValue)
        barrier.dstAccessMask = VkAccessFlags(VK_ACCESS_MEMORY_READ_BIT.rawValue | VK_ACCESS_MEMORY_WRITE_BIT.rawValue)
        barrier.oldLayout = old
        barrier.newLayout = new
        barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        barrier.image = texture.image
        barrier.subresourceRange = VkImageSubresourceRange(
            aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), baseMipLevel: UInt32(levels.lowerBound),
            levelCount: UInt32(levels.count), baseArrayLayer: 0, layerCount: 1)
        let allCommands = VkPipelineStageFlags(VK_PIPELINE_STAGE_ALL_COMMANDS_BIT.rawValue)
        context.functions.vkCmdPipelineBarrier(commandBuffer, allCommands, allCommands, 0, 0, nil, 0, nil, 1, &barrier)
    }

    func freeReleasedResources() {
        _ = context.functions.vkDeviceWaitIdle(context.device)
        for frame in frames { frame.recycle() }
        for destroy in retirement.takeAll() { destroy() }
    }

    func readPixels(of texture: GPUTexture) -> [UInt8]? {
        guard let texture = texture as? VulkanTexture else { return nil }
        let byteCount = texture.width * texture.height * texture.format.bytesPerPixel
        guard let readBack = VulkanBuffer.make(
            context: context, byteCount: byteCount, usage: VK_BUFFER_USAGE_TRANSFER_DST_BIT, memoryUse: .readBack) else { return nil }
        defer { readBack.destroy(context: context) }
        let submitted = submitAndWait { commandBuffer in
            transition(texture, to: VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, in: commandBuffer)
            var region = VkBufferImageCopy()
            region.imageSubresource = VkImageSubresourceLayers(
                aspectMask: VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), mipLevel: 0, baseArrayLayer: 0, layerCount: 1)
            region.imageExtent = VkExtent3D(width: UInt32(texture.width), height: UInt32(texture.height), depth: 1)
            context.functions.vkCmdCopyImageToBuffer(
                commandBuffer, texture.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, readBack.buffer, 1, &region)
            transition(texture, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
        }
        guard submitted, let mapped = readBack.mapped else { return nil }
        if readBack.allocation.type.flags & VkMemoryPropertyFlags(VK_MEMORY_PROPERTY_HOST_COHERENT_BIT.rawValue) == 0 {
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
        let functions = context.functions, device = context.device
        var poolInfo = VkCommandPoolCreateInfo()
        poolInfo.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        poolInfo.flags = VkCommandPoolCreateFlags(VK_COMMAND_POOL_CREATE_TRANSIENT_BIT.rawValue)
        poolInfo.queueFamilyIndex = context.queueFamily
        var pool: VulkanNullable<VkCommandPool> = VK_NULL_HANDLE
        guard functions.vkCreateCommandPool(device, &poolInfo, nil, &pool) == VK_SUCCESS, let pool = nonNull(pool) else { return false }
        defer { functions.vkDestroyCommandPool(device, pool, nil) }
        var allocateInfo = VkCommandBufferAllocateInfo()
        allocateInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        allocateInfo.commandPool = pool
        allocateInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        allocateInfo.commandBufferCount = 1
        var commandBuffer: VkCommandBuffer?
        guard functions.vkAllocateCommandBuffers(device, &allocateInfo, &commandBuffer) == VK_SUCCESS, let commandBuffer else { return false }
        var beginInfo = VkCommandBufferBeginInfo()
        beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        beginInfo.flags = VkCommandBufferUsageFlags(VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)
        guard functions.vkBeginCommandBuffer(commandBuffer, &beginInfo) == VK_SUCCESS else { return false }
        let staging = recordPendingCommands(into: commandBuffer)
        record(commandBuffer)
        guard functions.vkEndCommandBuffer(commandBuffer) == VK_SUCCESS else { return false }
        var commands: VkCommandBuffer? = commandBuffer
        let result = withUnsafePointer(to: &commands) { pointer in
            var submit = VkSubmitInfo()
            submit.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
            submit.commandBufferCount = 1
            submit.pCommandBuffers = pointer
            return context.withQueue { queue in
                let submitted = functions.vkQueueSubmit(queue, 1, &submit, VK_NULL_HANDLE)
                return submitted == VK_SUCCESS ? functions.vkQueueWaitIdle(queue) : submitted
            }
        }
        for buffer in staging { buffer.destroy(context: context) }
        return result == VK_SUCCESS
    }

    /// Records the pending uploads and layout changes; returns their staging buffers, which outlive the command buffer.
    func recordPendingCommands(into commandBuffer: VkCommandBuffer) -> [VulkanBuffer] {
        for command in pendingCommands { command(commandBuffer) }
        pendingCommands.removeAll()
        defer { pendingStaging.removeAll() }
        return pendingStaging
    }

    static func vulkanFormat(_ format: GPUTextureFormat) -> VkFormat {
        switch format {
        case .rgba8: VK_FORMAT_R8G8B8A8_UNORM
        case .bgra8: VK_FORMAT_B8G8R8A8_UNORM
        case .luminanceAlpha8: VK_FORMAT_R8G8_UNORM
        case .alpha8: VK_FORMAT_R8_UNORM
        }
    }

    /// Samples luminance-alpha as (l, l, l, a) and alpha as (0, 0, 0, a), as `GL_LUMINANCE_ALPHA` and `GL_ALPHA` did.
    static func swizzle(_ format: GPUTextureFormat) -> VkComponentMapping {
        switch format {
        case .rgba8, .bgra8:
            VkComponentMapping(r: VK_COMPONENT_SWIZZLE_IDENTITY, g: VK_COMPONENT_SWIZZLE_IDENTITY, b: VK_COMPONENT_SWIZZLE_IDENTITY, a: VK_COMPONENT_SWIZZLE_IDENTITY)
        case .luminanceAlpha8:
            VkComponentMapping(r: VK_COMPONENT_SWIZZLE_R, g: VK_COMPONENT_SWIZZLE_R, b: VK_COMPONENT_SWIZZLE_R, a: VK_COMPONENT_SWIZZLE_G)
        case .alpha8:
            VkComponentMapping(r: VK_COMPONENT_SWIZZLE_ZERO, g: VK_COMPONENT_SWIZZLE_ZERO, b: VK_COMPONENT_SWIZZLE_ZERO, a: VK_COMPONENT_SWIZZLE_R)
        }
    }

    // MARK: Pipelines

    /// The render pass drawing into `format`, cleared first; presenting passes end ready for the swapchain, the others for sampling.
    func renderPass(for format: VkFormat, presenting: Bool) -> (pass: VkRenderPass, pipeline: VkPipeline)? {
        if let existing = presenting ? presentingRenderPasses[format] : renderPasses[format] { return existing }
        let functions = context.functions, device = context.device
        var attachment = VkAttachmentDescription()
        attachment.format = format
        attachment.samples = VK_SAMPLE_COUNT_1_BIT
        attachment.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR
        attachment.storeOp = VK_ATTACHMENT_STORE_OP_STORE
        attachment.stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE
        attachment.stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE
        attachment.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
        attachment.finalLayout = presenting ? VK_IMAGE_LAYOUT_PRESENT_SRC_KHR : VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        var colourReference = VkAttachmentReference(attachment: 0, layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)
        var pass: VulkanNullable<VkRenderPass> = VK_NULL_HANDLE
        let passResult = withUnsafePointer(to: &colourReference) { colourPointer in
            var subpass = VkSubpassDescription()
            subpass.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS
            subpass.colorAttachmentCount = 1
            subpass.pColorAttachments = colourPointer
            // Earlier passes' writes (offscreen textures sampled here) and the previous use of the attachment come first.
            var dependency = VkSubpassDependency()
            dependency.srcSubpass = VK_SUBPASS_EXTERNAL
            dependency.dstSubpass = 0
            dependency.srcStageMask = VkPipelineStageFlags(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT.rawValue | VK_PIPELINE_STAGE_TRANSFER_BIT.rawValue)
            dependency.dstStageMask = VkPipelineStageFlags(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT.rawValue | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT.rawValue)
            dependency.srcAccessMask = VkAccessFlags(VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT.rawValue | VK_ACCESS_TRANSFER_WRITE_BIT.rawValue)
            dependency.dstAccessMask = VkAccessFlags(VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT.rawValue | VK_ACCESS_SHADER_READ_BIT.rawValue)
            return withUnsafePointer(to: &attachment) { attachmentPointer in
                withUnsafePointer(to: &subpass) { subpassPointer in
                    withUnsafePointer(to: &dependency) { dependencyPointer in
                        var info = VkRenderPassCreateInfo()
                        info.sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO
                        info.attachmentCount = 1
                        info.pAttachments = attachmentPointer
                        info.subpassCount = 1
                        info.pSubpasses = subpassPointer
                        info.dependencyCount = 1
                        info.pDependencies = dependencyPointer
                        return functions.vkCreateRenderPass(device, &info, nil, &pass)
                    }
                }
            }
        }
        guard passResult == VK_SUCCESS, let pass = nonNull(pass), let pipeline = makePipeline(for: pass) else { return nil }
        if presenting {
            presentingRenderPasses[format] = (pass, pipeline)
        } else {
            renderPasses[format] = (pass, pipeline)
        }
        return (pass, pipeline)
    }

    private func makePipeline(for renderPass: VkRenderPass) -> VkPipeline? {
        let functions = context.functions
        let entry = VulkanLoader.cString("main")
        var stages = [
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, pNext: nil, flags: 0, stage: VK_SHADER_STAGE_VERTEX_BIT,
                module: shaderModules.vertex, pName: entry, pSpecializationInfo: nil),
            VkPipelineShaderStageCreateInfo(
                sType: VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, pNext: nil, flags: 0, stage: VK_SHADER_STAGE_FRAGMENT_BIT,
                module: shaderModules.fragment, pName: entry, pSpecializationInfo: nil),
        ]
        var binding = VkVertexInputBindingDescription(binding: 0, stride: UInt32(GPUVertex.stride), inputRate: VK_VERTEX_INPUT_RATE_VERTEX)
        var attributes = (0 ..< 6).map {
            VkVertexInputAttributeDescription(location: UInt32($0), binding: 0, format: VK_FORMAT_R32G32B32A32_SFLOAT, offset: UInt32($0 * 16))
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
        // Premultiplied colours over what is there.
        var blend = VkPipelineColorBlendAttachmentState()
        blend.blendEnable = VkBool32(VK_TRUE)
        blend.srcColorBlendFactor = VK_BLEND_FACTOR_ONE
        blend.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        blend.colorBlendOp = VK_BLEND_OP_ADD
        blend.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE
        blend.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        blend.alphaBlendOp = VK_BLEND_OP_ADD
        blend.colorWriteMask = VkColorComponentFlags(0xF)
        var dynamicStates = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
        var pipeline: VulkanNullable<VkPipeline> = VK_NULL_HANDLE
        let result = withUnsafePointer(to: &binding) { bindingPointer in
            attributes.withUnsafeMutableBufferPointer { attributeBuffer in
                withUnsafePointer(to: &blend) { blendPointer in
                    dynamicStates.withUnsafeMutableBufferPointer { dynamicBuffer in
                        var vertexInput = VkPipelineVertexInputStateCreateInfo()
                        vertexInput.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO
                        vertexInput.vertexBindingDescriptionCount = 1
                        vertexInput.pVertexBindingDescriptions = bindingPointer
                        vertexInput.vertexAttributeDescriptionCount = UInt32(attributeBuffer.count)
                        vertexInput.pVertexAttributeDescriptions = UnsafePointer(attributeBuffer.baseAddress)
                        var colourBlend = VkPipelineColorBlendStateCreateInfo()
                        colourBlend.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO
                        colourBlend.attachmentCount = 1
                        colourBlend.pAttachments = blendPointer
                        var dynamic = VkPipelineDynamicStateCreateInfo()
                        dynamic.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO
                        dynamic.dynamicStateCount = UInt32(dynamicBuffer.count)
                        dynamic.pDynamicStates = UnsafePointer(dynamicBuffer.baseAddress)
                        return stages.withUnsafeMutableBufferPointer { stageBuffer in
                            var info = VkGraphicsPipelineCreateInfo()
                            info.sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO
                            info.stageCount = UInt32(stageBuffer.count)
                            info.pStages = UnsafePointer(stageBuffer.baseAddress)
                            info.layout = pipelineLayout
                            info.renderPass = renderPass
                            return withUnsafePointer(to: &vertexInput) { info.pVertexInputState = $0
                                return withUnsafePointer(to: &inputAssembly) { info.pInputAssemblyState = $0
                                    return withUnsafePointer(to: &viewportState) { info.pViewportState = $0
                                        return withUnsafePointer(to: &rasterization) { info.pRasterizationState = $0
                                            return withUnsafePointer(to: &multisample) { info.pMultisampleState = $0
                                                return withUnsafePointer(to: &colourBlend) { info.pColorBlendState = $0
                                                    return withUnsafePointer(to: &dynamic) { info.pDynamicState = $0
                                                        return functions.vkCreateGraphicsPipelines(
                                                            context.device, context.pipelineCache, 1, &info, nil, &pipeline)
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
            }
        }
        return result == VK_SUCCESS ? nonNull(pipeline) : nil
    }
}
#endif
