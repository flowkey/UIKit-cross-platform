#if os(Android)
import CVulkan
import VulkanCore
import CAndroidMedia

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
#endif
