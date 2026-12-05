internal import GPUCore
#if os(macOS)
internal import GPUCoreMetal
#elseif os(Android)
internal import GPUCoreVulkan
#endif

#if os(macOS)
typealias GPUPlatformDevice = MetalDevice
#elseif os(Android)
typealias GPUPlatformDevice = VulkanDevice
#endif

/// The process's GPU device, and the surface the screen is drawn into.
///
/// The device is made with the first texture or screen and lives as long as the process, so textures survive the
/// screen being torn down and made again.
@MainActor
enum GPU {
    static let device: GPUPlatformDevice? = makeDevice()

    /// The surface the window is drawn into, nil while there is nothing to draw into.
    ///
    /// On macOS it is the content view's layer. On Android it is the SurfaceView's window.
    static var screenSurface: GPUPlatformDevice.Surface? {
        didSet { CALayer.layerTreeIsDirty = true }
    }

    /// Waits for the frames drawn on the screen's surface and lets go of it, so its window can go.
    static func releaseScreenSurface() {
        guard let surface = screenSurface else {
            return
        }

        device?.releaseSurface(surface)
        screenSurface = nil

        #if os(Android)
        // The window must outlive its Vulkan surface, so the surface goes first.
        let window = surface.window
        _ = consume surface
        if let window {
            ANativeWindow_release(window)
        }
        #endif
    }
}
