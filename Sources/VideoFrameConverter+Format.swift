#if os(Android)
internal import CVulkan
internal import GPUCoreVulkan
import CAndroidMedia

extension VideoFrameConverter {
    /// How to sample `buffer`, an `AHardwareBuffer *` the decoder wrote, with the decoder's color signaling.
    ///
    /// `pictureHeight` is the height of the picture in the buffer. Nil when the device cannot sample the buffer.
    nonisolated static func format(
        of buffer: OpaquePointer,
        color: VideoColor,
        pictureHeight: Int,
        context: VulkanContext
    ) -> VulkanHardwareBufferFormat? {
        guard var format = VulkanHardwareBufferProperties(of: buffer, context: context)?.format else {
            return nil
        }

        if format.format == VK_FORMAT_UNDEFINED, format.externalFormat == 0 {
            // The emulator's driver takes a buffer's external format from the DRM fourcc its gralloc records.
            // That gralloc leaves it empty for YV12 buffers, which a software decoder outputs. The YV12 fourcc imports
            // them with the planes read in YUV order, so Cb and Cr are swapped back.
            var description = AHardwareBuffer_Desc()
            AHardwareBuffer_describe(buffer, &description)

            let yv12: UInt32 = 0x3231_5659
            guard description.format == yv12 else {
                return nil
            }

            format.externalFormat = UInt64(yv12)
            format.swizzle = [
                VK_COMPONENT_SWIZZLE_B.rawValue,
                VK_COMPONENT_SWIZZLE_IDENTITY.rawValue,
                VK_COMPONENT_SWIZZLE_R.rawValue,
                VK_COMPONENT_SWIZZLE_IDENTITY.rawValue,
            ]
        }

        // The decoder's signaling wins over the driver's suggestion.
        // Some drivers suggest a conversion without knowing the stream.
        // Unsignaled video is limited range.
        format.range = color.isFullRange ? VK_SAMPLER_YCBCR_RANGE_ITU_FULL : VK_SAMPLER_YCBCR_RANGE_ITU_NARROW
        format.model = switch color.model(pictureHeight: pictureHeight) {
        case .bt601: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_601
        case .bt709: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_709
        case .bt2020: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_2020
        }

        return format
    }
}
#endif
