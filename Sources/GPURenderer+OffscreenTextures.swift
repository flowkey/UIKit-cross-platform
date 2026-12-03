extension GPURenderer {
    /// Frees the group opacity textures, which the next group makes again.
    ///
    /// Nothing draws while the app is in the background.
    func freeOffscreenTextures() {
        groupTextures.removeAll()
        device.freeReleasedResources()
    }

    func groupTexture(width: Int, height: Int) -> GPUTexture? {
        defer { groupTexturesInUse += 1 }

        if groupTexturesInUse < groupTextures.count {
            let existing = groupTextures[groupTexturesInUse]
            if existing.width == width, existing.height == height {
                return existing
            }
        }

        let texture = device.makeTexture(
            width: width,
            height: height,
            format: .rgba8,
            mipmapped: false,
            isRenderTarget: true,
            pixels: nil,
            bytesPerRow: 0
        )

        guard let texture else {
            return nil
        }

        if groupTexturesInUse < groupTextures.count {
            groupTextures[groupTexturesInUse] = texture
        } else {
            groupTextures.append(texture)
        }

        return texture
    }

    /// Draws `body` into `image`, which was made with `CGImage(width:height:)`, to build a layer's cached `contents`.
    ///
    /// The image is cleared first, and drawn in its own pixels with no transform, clip or mask. The pass runs before
    /// the frame's screen pass.
    func drawIntoTexture(_ image: CGImage, _ body: () -> Void) {
        guard let texture = image.texture else {
            return
        }

        let recording = PassRecording(
            pass: GPUPass(target: texture),
            pointSize: CGSize(width: image.width, height: image.height),
            pixelsPerPoint: (1, 1),
            savedTransform: transform,
            savedClippingRect: clippingRect,
            savedMask: mask
        )

        beginPass(recording)
        transform = CATransform3DIdentity
        clippingRect = nil
        mask = nil

        body()

        guard let recorded = endPass() else {
            return
        }

        frame.passes.append(recorded.pass)
        transform = recorded.savedTransform
        clippingRect = recorded.savedClippingRect
        mask = recorded.savedMask
    }
}
