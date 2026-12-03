/// The process's GPU device: Metal on macOS, Vulkan on Android.
///
/// It is made with the first texture or screen and lives as long as the process, so textures survive the screen being
/// torn down and made again.
@MainActor
enum GPU {
    private static var isMade = false
    private static var shared: GPUDevice?

    static var device: GPUDevice? {
        if !isMade {
            isMade = true
            shared = makeDevice()
        }

        return shared
    }

    private static func makeDevice() -> GPUDevice? {
        #if os(macOS)
        return MetalGPUDevice()
        #elseif os(Android)
        return VulkanGPUDevice()
        #else
        return nil
        #endif
    }
}
