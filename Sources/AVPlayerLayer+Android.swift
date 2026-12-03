#if os(Android)
import CAndroidMedia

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
            player?.frameObserver = { CALayer.layerTreeIsDirty = true }
            frames.removeAll()
            wrappedBuffers.removeAll()
            shownFrame = nil
            CALayer.layerTreeIsDirty = true
        }
    }

    public var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet { CALayer.layerTreeIsDirty = true }
    }

    /// The textures frames are drawn into.
    ///
    /// One is shown while frames in flight may still read the others.
    private var frames: [VulkanTexture] = []
    private var nextFrame = 0
    private var shownFrame: VulkanTexture?

    /// The decoder's buffers, each wrapped for sampling the first time it is shown.
    private var wrappedBuffers: [OpaquePointer: VulkanVideoFrameImage] = [:]

    override func renderContent(at origin: CGPoint, opacity: Float, renderer: GPURenderer) {
        takeLatestFrame()
        guard let shownFrame, bounds.width > 0, bounds.height > 0 else {
            return
        }

        let videoAspect = CGFloat(shownFrame.width) / CGFloat(shownFrame.height)
        let boundsAspect = bounds.width / bounds.height
        var rect = CGRect(origin: origin + bounds.origin, size: bounds.size)
        var textureRect = CGRect(x: 0, y: 0, width: 1, height: 1)

        switch videoGravity {
        case .resize: break

        case .resizeAspectFill:
            if videoAspect > boundsAspect {
                textureRect.size.width = boundsAspect / videoAspect
                textureRect.origin.x = (1 - textureRect.width) / 2
            } else {
                textureRect.size.height = videoAspect / boundsAspect
                textureRect.origin.y = (1 - textureRect.height) / 2
            }

        case .resizeAspect:
            if videoAspect > boundsAspect {
                rect.size.height = bounds.width / videoAspect
                rect.origin.y += (bounds.height - rect.height) / 2
            } else {
                rect.size.width = bounds.height * videoAspect
                rect.origin.x += (bounds.width - rect.width) / 2
            }
        }

        renderer.blit(
            shownFrame,
            isPremultiplied: true,
            filter: .linear,
            in: rect,
            textureRect: textureRect,
            opacity: opacity
        )
    }

    /// Draws the decoder's newest image into the next texture, if there is one since the last.
    private func takeLatestFrame() {
        guard let imageReader = player?.playback?.imageReader, let device = GPU.device as? VulkanGPUDevice else {
            return
        }

        var image: OpaquePointer?
        guard AImageReader_acquireLatestImage(imageReader.reader, &image) == AMEDIA_OK, let image else {
            return
        }

        let ownedImage = AcquiredImage(image: image, reader: imageReader)

        var buffer: OpaquePointer?
        var width: Int32 = 0
        var height: Int32 = 0
        guard
            AImage_getHardwareBuffer(image, &buffer) == AMEDIA_OK,
            let buffer,
            AImage_getWidth(image, &width) == AMEDIA_OK,
            AImage_getHeight(image, &height) == AMEDIA_OK,
            width > 0,
            height > 0
        else {
            return
        }

        var crop = AImageCropRect()
        let hasCrop = AImage_getCropRect(image, &crop) == AMEDIA_OK
        let cropFitsWidth = 0 <= crop.left && crop.left < crop.right && crop.right <= width
        let cropFitsHeight = 0 <= crop.top && crop.top < crop.bottom && crop.bottom <= height
        if !(hasCrop && cropFitsWidth && cropFitsHeight) {
            crop = AImageCropRect(left: 0, top: 0, right: width, bottom: height)
        }

        let pictureWidth = Int(crop.right - crop.left)
        let pictureHeight = Int(crop.bottom - crop.top)
        let pictureSizeChanged = frames.first.map { $0.width != pictureWidth || $0.height != pictureHeight } ?? true
        if pictureSizeChanged {
            frames = (0 ..< 3).compactMap { _ in
                let texture = device.makeTexture(
                    width: pictureWidth,
                    height: pictureHeight,
                    format: .bgra8,
                    mipmapped: false,
                    isRenderTarget: true,
                    pixels: nil,
                    bytesPerRow: 0
                )

                return texture as? VulkanTexture
            }

            nextFrame = 0
        }

        if frames.isEmpty {
            return
        }

        let target = frames[nextFrame % frames.count]
        let textureCrop = SIMD4<Float>(
            Float(crop.left) / Float(width),
            Float(crop.top) / Float(height),
            Float(pictureWidth) / Float(width),
            Float(pictureHeight) / Float(height)
        )

        let drawn = device.drawVideoFrame(
            buffer,
            width: Int(width),
            height: Int(height),
            crop: textureCrop,
            color: player?.playback?.videoColor ?? .init(),
            into: target,
            wrappedBuffers: &wrappedBuffers,
            release: { ownedImage.release() }
        )

        guard drawn else {
            return
        }

        nextFrame = (nextFrame + 1) % frames.count
        shownFrame = target
    }
}

/// An image taken from the decoder's reader.
///
/// `release` returns it to the reader once the GPU has read it.
private final class AcquiredImage: @unchecked Sendable {
    private var image: OpaquePointer?
    private let reader: VideoImageReader

    init(image: OpaquePointer, reader: VideoImageReader) {
        self.image = image
        self.reader = reader
    }

    func release() {
        guard let image else {
            return
        }

        AImage_delete(image)
        self.image = nil
    }

    deinit { release() }
}
#endif
