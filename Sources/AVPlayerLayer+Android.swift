#if os(Android)
internal import GPUCoreVulkan

public enum AVLayerVideoGravity: Sendable {
    case resizeAspect, resizeAspectFill, resize
}

/// Shows an `AVPlayer`'s video.
///
/// Each decoded frame is a hardware buffer from the decoder. The GPU draws it into one of a few textures the layer
/// cycles through, as a `CAMetalLayer` cycles drawables, with no copy through the CPU.
public final class AVPlayerLayer: CALayer {
    public convenience init(player: AVPlayer?) {
        self.init()
        self.player = player
    }

    public var player: AVPlayer? {
        didSet {
            oldValue?.frameObserver = nil
            player?.frameObserver = { [weak self] in
                // Drawing lets go of finished frames' images, which the reader may need for the new one.
                if self?.importNewestImage() == false {
                    CALayer.layerTreeIsDirty = true
                }
            }

            targets.removeAll()
            frameTextures = VideoFrameTextures()
            shownTarget = nil
            CALayer.layerTreeIsDirty = true
        }
    }

    public var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet { CALayer.layerTreeIsDirty = true }
    }

    /// The textures frames are drawn into.
    ///
    /// One is shown while frames in flight may still read the others.
    var targets: [VulkanTexture] = []
    var nextTargetIndex = 0
    var shownTarget: VulkanTexture?

    var frameTextures = VideoFrameTextures()
    var converter: VideoFrameConverter?

    override func renderContent(at origin: CGPoint, opacity: Float, renderer: GPURenderer) {
        guard let picture = takeLatestFrame(into: renderer) ?? shownTarget, bounds.width > 0, bounds.height > 0 else {
            return
        }

        let videoAspect = CGFloat(picture.width) / CGFloat(picture.height)
        let layerRect = CGRect(origin: origin + bounds.origin, size: bounds.size)
        let (destination, textureRect) = videoGravity.placement(ofVideoAspect: videoAspect, in: layerRect)

        renderer.blit(
            picture,
            isPremultiplied: true,
            filter: .linear,
            in: destination,
            textureRect: textureRect,
            opacity: opacity,
            snapsToPixels: true
        )
    }
}
#endif
