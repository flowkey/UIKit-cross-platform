#if os(Android)
internal import CVulkan
internal import GPUCoreVulkan
import CAndroidMedia

extension VideoFrameConverter {
    /// How to sample `buffer`, an `AHardwareBuffer *` the decoder wrote and the device reports `properties` for, with
    /// the decoder's color signaling.
    ///
    /// `pictureHeight` is the height of the picture in the buffer. Nil when the device cannot sample the buffer.
    nonisolated static func format(
        of buffer: OpaquePointer,
        properties: VulkanHardwareBufferProperties,
        color: VideoColor,
        pictureHeight: Int
    ) -> VulkanHardwareBufferFormat? {
        var format = properties.format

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
        (format.model, format.range) = conversion(of: color, pictureHeight: pictureHeight)
        return format
    }

    /// How to sample planes copied from the decoder, laid out as `layout`, with the decoder's color signaling.
    ///
    /// Nil when the device cannot sample uploaded planes.
    static func format(
        ofPlanes layout: VideoPlanes.Layout,
        color: VideoColor,
        pictureHeight: Int,
        context: VulkanContext
    ) -> VulkanHardwareBufferFormat? {
        let identity = VK_COMPONENT_SWIZZLE_IDENTITY.rawValue
        let isInterleaved = layout.interleavedChroma != nil
        // Pairs with Cr first fill the components Cb is read from, so Cb and Cr are swapped back.
        let swizzle = isInterleaved && layout.crIsFirst
            ? [VK_COMPONENT_SWIZZLE_B.rawValue, identity, VK_COMPONENT_SWIZZLE_R.rawValue, identity]
            : [identity, identity, identity, identity]

        let (model, range) = conversion(of: color, pictureHeight: pictureHeight)
        return VulkanHardwareBufferFormat(
            uploadedPlanesOf: isInterleaved ? VK_FORMAT_G8_B8R8_2PLANE_420_UNORM : VK_FORMAT_G8_B8_R8_3PLANE_420_UNORM,
            model: model,
            range: range,
            swizzle: swizzle,
            context: context
        )
    }

    /// The conversion the decoder's color signaling asks for. Unsignaled video is limited range.
    nonisolated private static func conversion(
        of color: VideoColor,
        pictureHeight: Int
    ) -> (VkSamplerYcbcrModelConversion, VkSamplerYcbcrRange) {
        let model = switch color.model(pictureHeight: pictureHeight) {
        case .bt601: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_601
        case .bt709: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_709
        case .bt2020: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_2020
        }

        return (model, color.isFullRange ? VK_SAMPLER_YCBCR_RANGE_ITU_FULL : VK_SAMPLER_YCBCR_RANGE_ITU_NARROW)
    }
}
#endif
