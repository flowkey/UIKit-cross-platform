#if os(Android)
import CVulkan
import Synchronization
import VulkanCore

extension VulkanGPUDevice {
    func makeTexture(
        width: Int,
        height: Int,
        format: GPUTextureFormat,
        mipmapped: Bool,
        isRenderTarget: Bool,
        pixels: UnsafeRawBufferPointer?,
        bytesPerRow: Int
    ) -> GPUTexture? {
        guard width > 0, height > 0, width <= maxTextureSize, height <= maxTextureSize else {
            return nil
        }

        let mipLevelCount = mipmapped ? Int.bitWidth - max(width, height).leadingZeroBitCount : 1
        let texture = VulkanTexture.make(
            context: context,
            retirement: retirement,
            width: width,
            height: height,
            format: format,
            mipLevelCount: mipLevelCount,
            isRenderTarget: isRenderTarget
        )

        guard let texture else {
            return nil
        }

        if let pixels {
            replacePixels(of: texture, with: pixels, bytesPerRow: bytesPerRow)
        } else {
            pendingCommands.append { [unowned self] commandBuffer in
                transition(texture, to: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, in: commandBuffer)
            }
        }

        return texture
    }

    func replacePixels(of texture: GPUTexture, with pixels: UnsafeRawBufferPointer, bytesPerRow: Int) {
        guard let texture = texture as? VulkanTexture else {
            return
        }

        let packedBytesPerRow = texture.width * texture.format.bytesPerPixel
        guard pixels.holdsRows(texture.height, bytesPerRow: bytesPerRow, packedBytesPerRow: packedBytesPerRow) else {
            return
        }

        let staging = VulkanBuffer.make(
            context: context,
            byteCount: packedBytesPerRow * texture.height,
            usage: VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
            memoryUse: .staging
        )

        guard let staging, let mapped = staging.mapped, let source = pixels.baseAddress else {
            return
        }

        for row in 0 ..< texture.height {
            let destination = mapped + row * packedBytesPerRow
            destination.copyMemory(from: source + row * bytesPerRow, byteCount: packedBytesPerRow)
        }

        pendingStaging.append(staging)
        pendingCommands.append { [unowned self] commandBuffer in
            transition(texture, to: VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, in: commandBuffer)

            var region = VkBufferImageCopy()
            region.imageSubresource = Self.colorLayers(mipLevel: 0)
            region.imageExtent = VkExtent3D(
                width: UInt32(clamping: texture.width),
                height: UInt32(clamping: texture.height),
                depth: 1
            )

            context.functions.vkCmdCopyBufferToImage(
                commandBuffer,
                staging.buffer,
                texture.image,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &region
            )

            finishLevels(of: texture, in: commandBuffer)
        }
    }
}
#endif
