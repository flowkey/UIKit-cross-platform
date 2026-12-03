#if os(Android)
import CVulkan
import VulkanCore

extension VulkanGPUDevice {
    func draw(_ frame: GPUFrame) -> Bool {
        guard let screen, let pixelSize = screenPixelSize, let resources = frames.first else {
            return false
        }

        let functions = context.functions
        let device = context.device
        resources.recycle()
        // What was released since the last frame is destroyed once this frame, and so every earlier one, has finished.
        resources.retired.append(contentsOf: retirement.takeAll())

        guard
            readySwapchain(of: screen, pixelSize: pixelSize),
            let swapchainResources = screen.swapchain.resources,
            let acquire = functions.vkAcquireNextImageKHR
        else {
            return false
        }

        var imageIndex: UInt32 = 0
        let acquireResult = acquire(
            device,
            swapchainResources.swapchain,
            UInt64.max,
            resources.imageAvailable,
            VK_NULL_HANDLE,
            &imageIndex
        )

        if acquireResult == VK_ERROR_OUT_OF_DATE_KHR {
            screen.swapchain.isOutOfDate = true
        }

        let imageIsAcquired = acquireResult == VK_SUCCESS || acquireResult == VK_SUBOPTIMAL_KHR
        guard
            imageIsAcquired,
            let framebufferIndex = Int(exactly: imageIndex),
            screen.framebuffers.indices.contains(framebufferIndex),
            swapchainResources.renderFinished.indices.contains(framebufferIndex)
        else {
            return false
        }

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
            frame.vertices.withUnsafeBytes { vertexBytes in
                if let baseAddress = vertexBytes.baseAddress {
                    mapped.copyMemory(from: baseAddress, byteCount: vertexByteCount)
                }
            }
        }

        for pass in frame.passes {
            if let texture = pass.target as? VulkanTexture {
                guard let (renderPass, pipeline) = renderPass(for: texture.vulkanFormat, presenting: false) else {
                    continue
                }

                if texture.framebuffer == nil {
                    texture.framebuffer = makeFramebuffer(
                        view: texture.view,
                        renderPass: renderPass,
                        width: UInt32(clamping: texture.width),
                        height: UInt32(clamping: texture.height)
                    )
                }

                guard let framebuffer = texture.framebuffer else {
                    continue
                }

                record(
                    pass,
                    renderPass: renderPass,
                    pipeline: pipeline,
                    framebuffer: framebuffer,
                    width: texture.width,
                    height: texture.height,
                    vertexBuffer: vertexBuffer,
                    resources: resources
                )

                texture.layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
            } else {
                guard let (renderPass, pipeline) = renderPass(for: screen.swapchain.format, presenting: true) else {
                    continue
                }

                record(
                    pass,
                    renderPass: renderPass,
                    pipeline: pipeline,
                    framebuffer: screen.framebuffers[framebufferIndex],
                    width: Int(screen.swapchain.extent.width),
                    height: Int(screen.swapchain.extent.height),
                    transform: screen.swapchain.transform,
                    vertexBuffer: vertexBuffer,
                    resources: resources
                )
            }
        }

        _ = functions.vkEndCommandBuffer(commandBuffer)

        let waitSemaphores: [VulkanNullable<VkSemaphore>] = [resources.imageAvailable]
        let waitStages = [VkPipelineStageFlags(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT.rawValue)]
        let signalSemaphores: [VulkanNullable<VkSemaphore>] = [swapchainResources.renderFinished[framebufferIndex]]
        let commandBuffers: [VkCommandBuffer?] = [commandBuffer]
        let submitResult = context.withQueue {
            VulkanCoreQueueSubmit(
                functions.vkQueueSubmit,
                $0,
                waitSemaphores.span,
                waitStages.span,
                commandBuffers.span,
                signalSemaphores.span,
                resources.fence
            )
        }

        frames = Array(frames.dropFirst()) + [resources]
        guard submitResult == VK_SUCCESS, let present = functions.vkQueuePresentKHR else {
            return false
        }

        let swapchains: [VulkanNullable<VkSwapchainKHR>] = [swapchainResources.swapchain]
        let imageIndices = [imageIndex]
        let presentResult = context.withQueue {
            VulkanCoreQueuePresent(present, $0, signalSemaphores.span, swapchains.span, imageIndices.span)
        }

        if presentResult == VK_ERROR_OUT_OF_DATE_KHR {
            screen.swapchain.isOutOfDate = true
        }

        if presentResult == VK_SUBOPTIMAL_KHR, screen.swapchain.surfaceDiffers() {
            screen.swapchain.extentChanged = true
        }

        return presentResult == VK_SUCCESS || presentResult == VK_SUBOPTIMAL_KHR
    }
}
#endif
