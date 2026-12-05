#if os(Android)
internal import GPUCoreVulkan
import CAndroidMedia

/// A decoder buffer as a texture, made once and drawn from each time the decoder hands the buffer out again.
///
/// It holds a reference to the buffer, so no other buffer can take its address while it is kept. Vulkan's import
/// holds its own, which keeps the buffer alive until the texture is destroyed.
final class VideoFrameTexture {
    let texture: VulkanTexture
    let format: VulkanHardwareBufferFormat
    private let buffer: OpaquePointer

    init(texture: VulkanTexture, buffer: OpaquePointer, format: VulkanHardwareBufferFormat) {
        AHardwareBuffer_acquire(buffer)
        self.texture = texture
        self.buffer = buffer
        self.format = format
    }

    deinit {
        AHardwareBuffer_release(buffer)
    }
}
#endif
