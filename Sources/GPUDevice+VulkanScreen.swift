#if os(Android)
import CVulkan
import VulkanCore

/// The window the frames are presented to.
///
/// It holds the window's surface, its swapchain and one framebuffer per swapchain image.
final class VulkanScreen {
    let surface: VulkanSurface
    let swapchain: VulkanSwapchain
    var framebuffers: [VkFramebuffer] = []
    /// Lets go of Android's `ANativeWindow` reference when the screen goes.
    let releaseWindow: () -> Void

    init(surface: VulkanSurface, releaseWindow: @escaping () -> Void) {
        self.surface = surface
        self.swapchain = VulkanSwapchain(surface: surface)
        self.releaseWindow = releaseWindow
    }
}

extension VulkanGPUDevice {
    func attachScreen(surface: VulkanSurface, releaseWindow: @escaping () -> Void) {
        detachScreen()
        screen = VulkanScreen(surface: surface, releaseWindow: releaseWindow)
        CALayer.layerTreeIsDirty = true
    }

    /// Waits for the GPU and destroys the swapchain, so the window can go.
    func detachScreen() {
        guard let screen else {
            return
        }

        _ = context.functions.vkDeviceWaitIdle(context.device)
        destroyFramebuffers(of: screen)
        screen.swapchain.resources?.destroy(context: context)
        screen.swapchain.resources = nil
        self.screen = nil
        screen.releaseWindow()
    }

    private func destroyFramebuffers(of screen: VulkanScreen) {
        for framebuffer in screen.framebuffers {
            context.functions.vkDestroyFramebuffer(context.device, framebuffer, nil)
        }

        screen.framebuffers.removeAll()
    }

    var screenPixelSize: (width: Int, height: Int)? {
        guard
            let screen,
            let getCapabilities = context.instanceFunctions.vkGetPhysicalDeviceSurfaceCapabilitiesKHR
        else {
            return nil
        }

        var capabilities = VkSurfaceCapabilitiesKHR()
        guard getCapabilities(context.physicalDevice, screen.surface.surface, &capabilities) == VK_SUCCESS else {
            return nil
        }

        let extentIsUndefined = capabilities.currentExtent.width == UInt32.max
        let extent = extentIsUndefined ? screen.swapchain.extent : capabilities.currentExtent
        guard extent.width > 0, extent.height > 0 else {
            return nil
        }

        return (Int(clamping: extent.width), Int(clamping: extent.height))
    }

    /// A swapchain of the window's size, made again when it went out of date or the window's size changed.
    func readySwapchain(of screen: VulkanScreen, pixelSize: (width: Int, height: Int)) -> Bool {
        let swapchain = screen.swapchain
        let width = UInt32(clamping: pixelSize.width)
        let height = UInt32(clamping: pixelSize.height)
        let widthChanged = swapchain.extent.width != width
        let heightChanged = swapchain.extent.height != height
        let sizeChanged = widthChanged || heightChanged
        if swapchain.resources != nil, !swapchain.isOutOfDate, !swapchain.extentChanged, !sizeChanged {
            return true
        }

        _ = context.functions.vkDeviceWaitIdle(context.device)
        destroyFramebuffers(of: screen)

        let (result, previousResources) = swapchain.recreate(width: width, height: height)
        previousResources?.destroy(context: context)
        guard
            result == VK_SUCCESS,
            let resources = swapchain.resources,
            let renderPass = renderPass(for: swapchain.format, presenting: true)?.pass
        else {
            return false
        }

        for view in resources.views {
            let framebuffer = makeFramebuffer(
                view: view,
                renderPass: renderPass,
                width: swapchain.imageExtent.width,
                height: swapchain.imageExtent.height
            )

            guard let framebuffer else {
                return false
            }

            screen.framebuffers.append(framebuffer)
        }

        return true
    }

    func makeFramebuffer(view: VkImageView, renderPass: VkRenderPass, width: UInt32, height: UInt32) -> VkFramebuffer? {
        let attachments: [VulkanNullable<VkImageView>] = [view]
        var framebuffer: VulkanNullable<VkFramebuffer> = VK_NULL_HANDLE
        let result = VulkanCoreCreateFramebuffer(
            context.functions.vkCreateFramebuffer,
            context.device,
            renderPass,
            attachments.span,
            width,
            height,
            &framebuffer
        )

        return result == VK_SUCCESS ? nonNull(framebuffer) : nil
    }
}
#endif

#if os(Android)
import JNI

@_silgen_name("ANativeWindow_fromSurface")
private func ANativeWindow_fromSurface(
    _ environment: UnsafeMutablePointer<JNIEnv>,
    _ surface: JavaObject
) -> UnsafeMutableRawPointer?

@_silgen_name("ANativeWindow_release")
private func ANativeWindow_release(_ window: UnsafeMutableRawPointer)

/// The SurfaceView's surface is ready or changed, and the renderer presents to it from now on.
@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_onNativeSurfaceReady")
public func onNativeSurfaceReady(
    environment: UnsafeMutablePointer<JNIEnv>,
    view: JavaObject,
    surface: JavaObject
) {
    guard
        let device = GPU.device as? VulkanGPUDevice,
        let window = ANativeWindow_fromSurface(environment, surface)
    else {
        return
    }

    if device.screen?.surface.window == window {
        // The same window, perhaps resized. The next frame compares its size with the swapchain's.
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

/// The surface is going away. The swapchain on it is destroyed before this returns.
@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_onNativeSurfaceLost")
public func onNativeSurfaceLost(environment: UnsafeMutablePointer<JNIEnv>, view: JavaObject) {
    (GPU.device as? VulkanGPUDevice)?.detachScreen()
}
#endif
