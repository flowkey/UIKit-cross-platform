#if os(Android)
import CVulkan
import VulkanCore
import CAndroidMedia

extension VulkanGPUDevice {
    /// The matrix coefficients of a MediaCodec color standard, as `ColorAspects::MatrixCoeffs`.
    ///
    /// The coefficients are:
    /// - 1: BT.709
    /// - 2: BT.470 M
    /// - 3: BT.601
    /// - 4: SMPTE 240M
    /// - 5: BT.2020
    /// - 6: BT.2020 constant luminance
    ///
    /// The standard is decoded as the platform's `ColorUtils` encodes it. Values up to 10 come from a table. From 64,
    /// primaries and coefficients are packed together. From 0x10000 they are vendor values.
    static func matrixCoefficients(ofStandard standard: Int) -> Int? {
        let table = [0, 1, 3, 1, 3, 4, 5, 6, 2, 5, 3]
        let extendedStart = 64
        let primariesCount = 7
        let coefficientsCount = 7
        let extendedEnd = extendedStart + primariesCount * coefficientsCount
        let vendorStart = 0x10000
        let vendorEnd = vendorStart + 0x100 * 0x100

        switch standard {
        case 0 ..< table.count: return table[standard]
        case extendedStart ..< extendedEnd: return (standard - extendedStart) / primariesCount
        case vendorStart ..< vendorEnd: return (standard - vendorStart) / 0x100
        default: return nil
        }
    }

    /// Draws the decoded frame in `buffer` into `target` before the next frame's drawing.
    ///
    /// - `buffer` is an `AHardwareBuffer *` of `width` x `height` pixels.
    /// - `crop`, in texture coordinates, is the picture.
    /// - `color` is the decoder's color signaling.
    /// - `wrappedBuffers` keeps each buffer's wrapping for the next time the decoder hands it out.
    /// - `release` runs once the GPU is done with the buffer.
    ///
    /// Returns false when the device cannot sample the buffer. `release` has then not been taken.
    func drawVideoFrame(
        _ buffer: OpaquePointer,
        width: Int,
        height: Int,
        crop: SIMD4<Float>,
        color: MediaPlayback.VideoColor,
        into target: VulkanTexture,
        wrappedBuffers: inout [OpaquePointer: VulkanVideoFrameImage],
        release: @escaping @Sendable () -> Void
    ) -> Bool {
        guard
            var properties = VulkanHardwareBufferProperties(of: buffer, context: context),
            let renderPass = renderPass(for: target.vulkanFormat, presenting: false)?.pass
        else {
            return false
        }

        if properties.format.format == VK_FORMAT_UNDEFINED, properties.format.externalFormat == 0 {
            // The emulator's driver takes a buffer's external format from the DRM fourcc its gralloc records.
            // That gralloc leaves it empty for YV12 buffers, which a software decoder outputs. The YV12 fourcc imports
            // them with the planes read in YUV order, so Cb and Cr are swapped back.
            var description = AHardwareBuffer_Desc()
            AHardwareBuffer_describe(buffer, &description)

            let yv12: UInt32 = 0x3231_5659
            guard description.format == yv12 else {
                return false
            }

            properties.format.externalFormat = UInt64(yv12)
            properties.format.swizzle = [
                VK_COMPONENT_SWIZZLE_B.rawValue,
                VK_COMPONENT_SWIZZLE_IDENTITY.rawValue,
                VK_COMPONENT_SWIZZLE_R.rawValue,
                VK_COMPONENT_SWIZZLE_IDENTITY.rawValue,
            ]
        }

        // The decoder's signaling wins over the driver's suggestion.
        // Some drivers suggest a conversion without knowing the stream.
        // Unsignaled video is limited range, BT.709 from HD up and BT.601 below.
        let fullRange = 1
        let isFullRange = color.range == fullRange
        properties.format.range = isFullRange ? VK_SAMPLER_YCBCR_RANGE_ITU_FULL : VK_SAMPLER_YCBCR_RANGE_ITU_NARROW

        let isHD = crop.w * Float(height) >= 720
        let bt709 = VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_709
        let bt601 = VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_601
        properties.format.model = switch color.standard.flatMap(Self.matrixCoefficients(ofStandard:)) {
        // BT.709, and SMPTE 240M, which Vulkan lacks.
        case 1, 4: bt709
        // BT.470 M, which BT.601 nearly equals, and BT.601.
        case 2, 3: bt601
        case 5, 6: VK_SAMPLER_YCBCR_MODEL_CONVERSION_YCBCR_2020
        default: isHD ? bt709 : bt601
        }

        guard let converter = videoConverter(for: properties.format, renderPass: renderPass) else {
            return false
        }

        if
            target.framebuffer == nil,
            let targetWidth = UInt32(exactly: target.width),
            let targetHeight = UInt32(exactly: target.height)
        {
            target.framebuffer = makeFramebuffer(
                view: target.view,
                renderPass: renderPass,
                width: targetWidth,
                height: targetHeight
            )
        }

        guard let framebuffer = target.framebuffer else {
            return false
        }

        let frameImage: VulkanVideoFrameImage
        if let wrapped = wrappedBuffers[buffer], wrapped.format == properties.format {
            frameImage = wrapped
        } else {
            let image = VulkanHardwareBufferImage(
                buffer: buffer,
                width: width,
                height: height,
                properties: properties,
                sampler: converter.sampler,
                context: context
            )

            guard let image else {
                return false
            }

            // A decoder cycles a few dozen buffers. More than this means it has made others, and the old ones go.
            if wrappedBuffers.count >= 64 {
                wrappedBuffers.removeAll()
            }

            frameImage = VulkanVideoFrameImage(
                image: image,
                buffer: buffer,
                format: properties.format,
                retirement: retirement
            )

            wrappedBuffers[buffer] = frameImage
        }

        pendingCommands.append { [retirement] commandBuffer in
            let freeDescriptorSet = converter.record(
                frameImage.image,
                crop: crop,
                into: target,
                renderPass: renderPass,
                framebuffer: framebuffer,
                commandBuffer: commandBuffer
            )

            retirement.retire {
                freeDescriptorSet?()
                withExtendedLifetime(frameImage) {}
                release()
            }
        }

        return true
    }

    /// The converter for `format`, made and kept on first use. Nil when the device cannot make one.
    private func videoConverter(
        for format: VulkanHardwareBufferFormat,
        renderPass: VkRenderPass
    ) -> VulkanVideoConverter? {
        if let converter = videoConverters.first(where: { $0.sampler.format == format }) {
            return converter
        }

        guard let converter = VulkanVideoConverter(format: format, renderPass: renderPass, context: context) else {
            return nil
        }

        videoConverters.append(converter)
        return converter
    }
}
#endif
