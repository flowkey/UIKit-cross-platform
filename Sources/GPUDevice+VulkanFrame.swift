#if os(Android) || (os(macOS) && canImport(VulkanCore))
import CVulkan
import VulkanCore

/// What one frame in flight owns: its command buffer, the fence it is waited on with, the semaphore its swapchain image
/// arrives on, its vertex buffer, its descriptor sets, and what can be destroyed once it has finished.
final class VulkanFrameResources {
    static let framesInFlight = 2
    /// Sets one descriptor pool holds; a frame takes another pool when a pool runs out.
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
        let functions = context.functions, device = context.device
        var poolInfo = VkCommandPoolCreateInfo()
        poolInfo.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        poolInfo.flags = VkCommandPoolCreateFlags(VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT.rawValue)
        poolInfo.queueFamilyIndex = context.queueFamily
        var pool: VulkanNullable<VkCommandPool> = VK_NULL_HANDLE
        guard functions.vkCreateCommandPool(device, &poolInfo, nil, &pool) == VK_SUCCESS, let pool = nonNull(pool) else { return nil }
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
        guard functions.vkAllocateCommandBuffers(device, &allocateInfo, &commandBuffer) == VK_SUCCESS, let commandBuffer,
              functions.vkCreateFence(device, &fenceInfo, nil, &fence) == VK_SUCCESS, let fence = nonNull(fence),
              functions.vkCreateSemaphore(device, &semaphoreInfo, nil, &semaphore) == VK_SUCCESS, let semaphore = nonNull(semaphore)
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
        let functions = context.functions, device = context.device
        var fences: VulkanNullable<VkFence> = fence
        _ = functions.vkWaitForFences(device, 1, &fences, VkBool32(VK_TRUE), UInt64.max)
        for destroy in retired { destroy() }
        retired.removeAll()
        for buffer in staging { buffer.destroy(context: context) }
        staging.removeAll()
        for pool in descriptorPools { _ = functions.vkResetDescriptorPool(device, pool, 0) }
        descriptorPoolsInUse = descriptorPools.isEmpty ? 0 : 1
    }

    /// A vertex buffer of at least `byteCount` bytes, grown to twice what is needed when too small.
    func vertexBuffer(byteCount: Int) -> VulkanBuffer? {
        if let vertexBuffer, vertexBuffer.byteCount >= byteCount { return vertexBuffer }
        if let old = vertexBuffer { retired.append { [context] in old.destroy(context: context) } }
        vertexBuffer = VulkanBuffer.make(
            context: context, byteCount: max(byteCount * 2, 64 * 1024), usage: VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, memoryUse: .staging)
        return vertexBuffer
    }

    func allocateDescriptorSet(layout: VkDescriptorSetLayout) -> VkDescriptorSet? {
        let functions = context.functions, device = context.device
        while true {
            if descriptorPoolsInUse == 0 || descriptorPoolsInUse > descriptorPools.count {
                guard let pool = makeDescriptorPool() else { return nil }
                descriptorPools.append(pool)
                descriptorPoolsInUse = descriptorPools.count
            }
            var layoutPointer: VulkanNullable<VkDescriptorSetLayout> = layout
            var set: VulkanNullable<VkDescriptorSet> = VK_NULL_HANDLE
            let result = withUnsafePointer(to: &layoutPointer) { pointer in
                var info = VkDescriptorSetAllocateInfo()
                info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO
                info.descriptorPool = descriptorPools[descriptorPoolsInUse - 1]
                info.descriptorSetCount = 1
                info.pSetLayouts = pointer
                return functions.vkAllocateDescriptorSets(device, &info, &set)
            }
            if result == VK_SUCCESS { return nonNull(set) }
            // This pool is full: the next one, made when there is none.
            descriptorPoolsInUse += 1
        }
    }

    private func makeDescriptorPool() -> VkDescriptorPool? {
        var size = VkDescriptorPoolSize(type: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, descriptorCount: Self.setsPerPool * 2)
        var pool: VulkanNullable<VkDescriptorPool> = VK_NULL_HANDLE
        let result = withUnsafePointer(to: &size) { sizePointer in
            var info = VkDescriptorPoolCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO
            info.maxSets = Self.setsPerPool
            info.poolSizeCount = 1
            info.pPoolSizes = sizePointer
            return context.functions.vkCreateDescriptorPool(context.device, &info, nil, &pool)
        }
        return result == VK_SUCCESS ? nonNull(pool) : nil
    }
}

/// The window the frames are presented to: its surface, swapchain and one framebuffer per swapchain image.
final class VulkanScreen {
    let surface: VulkanSurface
    let swapchain: VulkanSwapchain
    var framebuffers: [VkFramebuffer] = []
    /// Lets go of the window when the screen goes (Android's `ANativeWindow` reference).
    let releaseWindow: () -> Void

    init(surface: VulkanSurface, releaseWindow: @escaping () -> Void) {
        self.surface = surface
        self.swapchain = VulkanSwapchain(surface: surface)
        self.releaseWindow = releaseWindow
    }
}

extension VulkanGPUDevice {
    // MARK: Screen

    func attachScreen(surface: VulkanSurface, releaseWindow: @escaping () -> Void) {
        detachScreen()
        screen = VulkanScreen(surface: surface, releaseWindow: releaseWindow)
        CALayer.layerTreeIsDirty = true
    }

    /// Waits for the GPU and destroys the swapchain, so the window can go.
    func detachScreen() {
        guard let screen else { return }
        let functions = context.functions, device = context.device
        _ = functions.vkDeviceWaitIdle(device)
        destroyFramebuffers(of: screen)
        screen.swapchain.resources?.destroy(context: context)
        screen.swapchain.resources = nil
        self.screen = nil
        screen.releaseWindow()
    }

    private func destroyFramebuffers(of screen: VulkanScreen) {
        for framebuffer in screen.framebuffers { context.functions.vkDestroyFramebuffer(context.device, framebuffer, nil) }
        screen.framebuffers.removeAll()
    }

    var screenPixelSize: (width: Int, height: Int)? {
        guard let screen, let getCapabilities = context.instanceFunctions.vkGetPhysicalDeviceSurfaceCapabilitiesKHR else { return nil }
        var capabilities = VkSurfaceCapabilitiesKHR()
        guard getCapabilities(context.physicalDevice, screen.surface.surface, &capabilities) == VK_SUCCESS else { return nil }
        let extent = capabilities.currentExtent.width == UInt32.max ? screen.swapchain.extent : capabilities.currentExtent
        guard extent.width > 0, extent.height > 0 else { return nil }
        return (Int(extent.width), Int(extent.height))
    }

    /// A swapchain of the window's size, made again when it went out of date or the window's size changed.
    private func readySwapchain(of screen: VulkanScreen, pixelSize: (width: Int, height: Int)) -> Bool {
        let swapchain = screen.swapchain
        let sizeChanged = swapchain.extent.width != UInt32(pixelSize.width) || swapchain.extent.height != UInt32(pixelSize.height)
        if swapchain.resources != nil, !swapchain.isOutOfDate, !swapchain.extentChanged, !sizeChanged { return true }
        _ = context.functions.vkDeviceWaitIdle(context.device)
        destroyFramebuffers(of: screen)
        let (result, old) = swapchain.recreate(width: UInt32(pixelSize.width), height: UInt32(pixelSize.height))
        old?.destroy(context: context)
        guard result == VK_SUCCESS, let resources = swapchain.resources,
              let renderPass = renderPass(for: swapchain.format, presenting: true)?.pass else { return false }
        for view in resources.views {
            guard let framebuffer = makeFramebuffer(view: view, renderPass: renderPass, width: swapchain.imageExtent.width,
                                                    height: swapchain.imageExtent.height) else { return false }
            screen.framebuffers.append(framebuffer)
        }
        return true
    }

    func makeFramebuffer(view: VkImageView, renderPass: VkRenderPass, width: UInt32, height: UInt32) -> VkFramebuffer? {
        var attachment: VulkanNullable<VkImageView> = view
        var framebuffer: VulkanNullable<VkFramebuffer> = VK_NULL_HANDLE
        let result = withUnsafePointer(to: &attachment) { pointer in
            var info = VkFramebufferCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO
            info.renderPass = renderPass
            info.attachmentCount = 1
            info.pAttachments = pointer
            info.width = width
            info.height = height
            info.layers = 1
            return context.functions.vkCreateFramebuffer(context.device, &info, nil, &framebuffer)
        }
        return result == VK_SUCCESS ? nonNull(framebuffer) : nil
    }

    // MARK: Frames

    func draw(_ frame: GPUFrame) -> Bool {
        guard let screen, let pixelSize = screenPixelSize else { return false }
        let functions = context.functions, device = context.device
        let resources = frames[frameIndex]
        resources.recycle()
        // Released since the last frame: destroyed once this frame, and so every earlier one, has finished.
        resources.retired.append(contentsOf: retirement.takeAll())

        guard readySwapchain(of: screen, pixelSize: pixelSize), let swapchainResources = screen.swapchain.resources,
              let acquire = functions.vkAcquireNextImageKHR else { return false }
        var imageIndex: UInt32 = 0
        let acquired = acquire(device, swapchainResources.swapchain, UInt64.max, resources.imageAvailable, VK_NULL_HANDLE, &imageIndex)
        if acquired == VK_ERROR_OUT_OF_DATE_KHR { screen.swapchain.isOutOfDate = true }
        guard acquired == VK_SUCCESS || acquired == VK_SUBOPTIMAL_KHR else { return false }

        var fences: VulkanNullable<VkFence> = resources.fence
        _ = functions.vkResetFences(device, 1, &fences)
        let commandBuffer = resources.commandBuffer
        _ = functions.vkResetCommandBuffer(commandBuffer, 0)
        var beginInfo = VkCommandBufferBeginInfo()
        beginInfo.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        beginInfo.flags = VkCommandBufferUsageFlags(VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue)
        _ = functions.vkBeginCommandBuffer(commandBuffer, &beginInfo)
        resources.staging.append(contentsOf: recordPendingCommands(into: commandBuffer))

        let vertexByteCount = frame.vertices.count * GPUVertex.stride
        let vertexBuffer = vertexByteCount > 0 ? resources.vertexBuffer(byteCount: vertexByteCount) : nil
        if let vertexBuffer, let mapped = vertexBuffer.mapped {
            frame.vertices.withUnsafeBytes { mapped.copyMemory(from: $0.baseAddress!, byteCount: vertexByteCount) }
        }

        for pass in frame.passes {
            if let texture = pass.target as? VulkanTexture {
                guard let (renderPass, pipeline) = renderPass(for: texture.vulkanFormat, presenting: false) else { continue }
                if texture.framebuffer == nil {
                    texture.framebuffer = makeFramebuffer(
                        view: texture.view, renderPass: renderPass, width: UInt32(texture.width), height: UInt32(texture.height))
                }
                guard let framebuffer = texture.framebuffer else { continue }
                record(pass, renderPass: renderPass, pipeline: pipeline, framebuffer: framebuffer, width: texture.width,
                       height: texture.height, vertexBuffer: vertexBuffer, resources: resources)
                texture.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
            } else {
                guard let (renderPass, pipeline) = renderPass(for: screen.swapchain.format, presenting: true) else { continue }
                record(pass, renderPass: renderPass, pipeline: pipeline, framebuffer: screen.framebuffers[Int(imageIndex)],
                       width: Int(screen.swapchain.extent.width), height: Int(screen.swapchain.extent.height),
                       transform: screen.swapchain.transform, vertexBuffer: vertexBuffer, resources: resources)
            }
        }
        _ = functions.vkEndCommandBuffer(commandBuffer)

        var waitSemaphore: VulkanNullable<VkSemaphore> = resources.imageAvailable
        var waitStage = VkPipelineStageFlags(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT.rawValue)
        var signalSemaphore: VulkanNullable<VkSemaphore> = swapchainResources.renderFinished[Int(imageIndex)]
        var commands: VkCommandBuffer? = commandBuffer
        let submitted = withUnsafePointer(to: &waitSemaphore) { waitPointer in
            withUnsafePointer(to: &waitStage) { stagePointer in
                withUnsafePointer(to: &signalSemaphore) { signalPointer in
                    withUnsafePointer(to: &commands) { commandPointer in
                        var submit = VkSubmitInfo()
                        submit.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
                        submit.waitSemaphoreCount = 1
                        submit.pWaitSemaphores = waitPointer
                        submit.pWaitDstStageMask = stagePointer
                        submit.commandBufferCount = 1
                        submit.pCommandBuffers = commandPointer
                        submit.signalSemaphoreCount = 1
                        submit.pSignalSemaphores = signalPointer
                        return context.withQueue { functions.vkQueueSubmit($0, 1, &submit, resources.fence) }
                    }
                }
            }
        }
        frameIndex = (frameIndex + 1) % frames.count
        guard submitted == VK_SUCCESS, let present = functions.vkQueuePresentKHR else { return false }

        var swapchain: VulkanNullable<VkSwapchainKHR> = swapchainResources.swapchain
        let presented = withUnsafePointer(to: &signalSemaphore) { signalPointer in
            withUnsafePointer(to: &swapchain) { swapchainPointer in
                withUnsafePointer(to: &imageIndex) { indexPointer in
                    var info = VkPresentInfoKHR()
                    info.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR
                    info.waitSemaphoreCount = 1
                    info.pWaitSemaphores = signalPointer
                    info.swapchainCount = 1
                    info.pSwapchains = swapchainPointer
                    info.pImageIndices = indexPointer
                    return context.withQueue { present($0, &info) }
                }
            }
        }
        if presented == VK_ERROR_OUT_OF_DATE_KHR { screen.swapchain.isOutOfDate = true }
        if presented == VK_SUBOPTIMAL_KHR, screen.swapchain.surfaceDiffers() { screen.swapchain.extentChanged = true }
        return presented == VK_SUCCESS || presented == VK_SUBOPTIMAL_KHR
    }

    /// Records `pass`, whose rectangles are in a `width` x `height` target that the framebuffer holds turned by `transform`.
    private func record(
        _ pass: GPUPass, renderPass: VkRenderPass, pipeline: VkPipeline, framebuffer: VkFramebuffer, width: Int, height: Int,
        transform: VkSurfaceTransformFlagBitsKHR = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR, vertexBuffer: VulkanBuffer?,
        resources: VulkanFrameResources
    ) {
        let functions = context.functions, commandBuffer = resources.commandBuffer
        var clear = VkClearValue()
        clear.color = VkClearColorValue(float32: (0, 0, 0, 0))
        let area = pass.area ?? GPUPixelRect(x: 0, y: 0, width: width, height: height)
        let renderArea = Self.turned(area, width: width, height: height, by: transform)
        withUnsafePointer(to: &clear) { clearPointer in
            var begin = VkRenderPassBeginInfo()
            begin.sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO
            begin.renderPass = renderPass
            begin.framebuffer = framebuffer
            begin.renderArea = renderArea
            begin.clearValueCount = 1
            begin.pClearValues = clearPointer
            functions.vkCmdBeginRenderPass(commandBuffer, &begin, VK_SUBPASS_CONTENTS_INLINE)
        }
        defer { functions.vkCmdEndRenderPass(commandBuffer) }
        guard let vertexBuffer, !pass.batches.isEmpty else { return }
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
        functions.vkCmdPushConstants(
            commandBuffer, pipelineLayout, VkShaderStageFlags(VK_SHADER_STAGE_VERTEX_BIT.rawValue | VK_SHADER_STAGE_FRAGMENT_BIT.rawValue),
            0, UInt32(MemoryLayout<UInt32>.size), &quarterTurns)
        let framebufferWidth = quarterTurns % 2 == 1 ? height : width, framebufferHeight = quarterTurns % 2 == 1 ? width : height
        // Clip space is y up; a negative height maps its top onto the target's first row.
        var viewport = VkViewport(
            x: 0, y: Float(framebufferHeight), width: Float(framebufferWidth), height: -Float(framebufferHeight), minDepth: 0, maxDepth: 1)
        functions.vkCmdSetViewport(commandBuffer, 0, 1, &viewport)

        var descriptorSets: [DescriptorKey: VkDescriptorSet] = [:]
        for batch in pass.batches {
            var scissor = renderArea
            if let rect = batch.scissor {
                let x = min(max(rect.x, area.x), area.x + area.width), y = min(max(rect.y, area.y), area.y + area.height)
                let clippedWidth = min(rect.x + rect.width, area.x + area.width) - x
                let clippedHeight = min(rect.y + rect.height, area.y + area.height) - y
                guard clippedWidth > 0, clippedHeight > 0 else { continue }
                scissor = Self.turned(
                    GPUPixelRect(x: x, y: y, width: clippedWidth, height: clippedHeight), width: width, height: height, by: transform)
            }
            functions.vkCmdSetScissor(commandBuffer, 0, 1, &scissor)
            let texture = batch.texture as? VulkanTexture ?? emptyTexture!
            let mask = batch.mask as? VulkanTexture ?? emptyTexture!
            let sampler = batch.filter == .trilinear ? trilinearSampler : linearSampler
            let key = DescriptorKey(texture: ObjectIdentifier(texture), mask: ObjectIdentifier(mask), filter: batch.filter)
            let set: VkDescriptorSet
            if let existing = descriptorSets[key] {
                set = existing
            } else {
                guard let made = resources.allocateDescriptorSet(layout: descriptorSetLayout) else { continue }
                write(texture: texture, sampler: sampler, mask: mask, into: made)
                descriptorSets[key] = made
                set = made
            }
            var setPointer: VulkanNullable<VkDescriptorSet> = set
            functions.vkCmdBindDescriptorSets(commandBuffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout, 0, 1, &setPointer, 0, nil)
            functions.vkCmdDraw(commandBuffer, UInt32(batch.vertexCount), 1, UInt32(batch.firstVertex), 0)
        }
    }

    /// Where `rect`, in a `width` x `height` target, lands in that target's pixels turned clockwise by `transform`.
    static func turned(_ rect: GPUPixelRect, width: Int, height: Int, by transform: VkSurfaceTransformFlagBitsKHR) -> VkRect2D {
        let (x, y, turnedWidth, turnedHeight) = switch transform {
        case VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR: (height - rect.y - rect.height, rect.x, rect.height, rect.width)
        case VK_SURFACE_TRANSFORM_ROTATE_180_BIT_KHR: (width - rect.x - rect.width, height - rect.y - rect.height, rect.width, rect.height)
        case VK_SURFACE_TRANSFORM_ROTATE_270_BIT_KHR: (rect.y, width - rect.x - rect.width, rect.height, rect.width)
        default: (rect.x, rect.y, rect.width, rect.height)
        }
        return VkRect2D(
            offset: VkOffset2D(x: Int32(x), y: Int32(y)), extent: VkExtent2D(width: UInt32(turnedWidth), height: UInt32(turnedHeight)))
    }

    private func write(texture: VulkanTexture, sampler: VkSampler, mask: VulkanTexture, into set: VkDescriptorSet) {
        var images = [
            VkDescriptorImageInfo(sampler: sampler, imageView: texture.view, imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL),
            VkDescriptorImageInfo(sampler: linearSampler, imageView: mask.view, imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL),
        ]
        images.withUnsafeMutableBufferPointer { buffer in
            var writes = (0 ..< 2).map { binding in
                var write = VkWriteDescriptorSet()
                write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
                write.dstSet = set
                write.dstBinding = UInt32(binding)
                write.descriptorCount = 1
                write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
                write.pImageInfo = UnsafePointer(buffer.baseAddress! + binding)
                return write
            }
            context.functions.vkUpdateDescriptorSets(context.device, 2, &writes, 0, nil)
        }
    }
}

/// Batches drawing with the same texture, mask and sampler share a descriptor set within a pass.
private struct DescriptorKey: Hashable {
    let texture: ObjectIdentifier
    let mask: ObjectIdentifier
    let filter: GPUSamplerFilter
}
#endif

#if os(macOS) && canImport(VulkanCore)
import QuartzCore
import class AppKit.NSView

extension VulkanGPUDevice {
    /// Presents into a `CAMetalLayer` backing `view`, through MoltenVK.
    func attach(to view: NSView, scale: CGFloat) {
        let layer = CAMetalLayer()
        layer.isOpaque = false
        layer.contentsScale = scale
        view.wantsLayer = true
        view.layer = layer
        guard let surface = VulkanSurface.makeMetal(context: context, layer: Unmanaged.passUnretained(layer).toOpaque()) else { return }
        attachScreen(surface: surface, releaseWindow: { withExtendedLifetime(layer) {} })
    }
}
#endif

#if os(Android)
import JNI

@_silgen_name("ANativeWindow_fromSurface")
private func ANativeWindow_fromSurface(_ environment: UnsafeMutablePointer<JNIEnv>, _ surface: JavaObject) -> UnsafeMutableRawPointer?

@_silgen_name("ANativeWindow_release")
private func ANativeWindow_release(_ window: UnsafeMutableRawPointer)

/// The SurfaceView's surface is ready, or changed: the renderer presents to it from now on.
@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_onNativeSurfaceReady")
public func onNativeSurfaceReady(environment: UnsafeMutablePointer<JNIEnv>, view: JavaObject, surface: JavaObject) {
    guard let device = GPU.device as? VulkanGPUDevice, let window = ANativeWindow_fromSurface(environment, surface) else { return }
    if device.screen?.surface.window == window {
        // The same window, perhaps resized: the next frame compares its size with the swapchain's.
        ANativeWindow_release(window)
        CALayer.layerTreeIsDirty = true
        return
    }
    guard let surface = VulkanSurface.makeAndroid(context: device.context, window: window) else {
        ANativeWindow_release(window)
        return
    }
    device.attachScreen(surface: surface, releaseWindow: { ANativeWindow_release(window) })
}

/// The surface is going away: the swapchain on it is destroyed before this returns.
@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_onNativeSurfaceLost")
public func onNativeSurfaceLost(environment: UnsafeMutablePointer<JNIEnv>, view: JavaObject) {
    (GPU.device as? VulkanGPUDevice)?.detachScreen()
}
#endif
