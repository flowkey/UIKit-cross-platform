/// Records what the layer tree draws in a frame (`GPUFrame`) and hands it to the GPU device.
///
/// Positions go through the current `transform`, from layer coordinates to the target's points, and then through an
/// orthographic projection onto the target. The shader evaluates shapes and masks in layer coordinates.
@MainActor
final class GPURenderer {
    let device: GPUDevice

    /// Layer coordinates to the target's points.
    var transform = CATransform3DIdentity
    /// In the target's points. Nil draws everywhere.
    var clippingRect: CGRect?
    /// The image whose alpha multiplies what is drawn, and its frame in layer coordinates.
    var mask: (image: CGImage, frame: CGRect)?

    var frame = GPUFrame()
    /// The pass being recorded last, and those it interrupted.
    var passes: [PassRecording] = []

    /// Offscreen textures for group opacity, reused across frames. Each group in a frame gets its own.
    var groupTextures: [GPUTexture] = []
    var groupTexturesInUse = 0

    struct PassRecording {
        var pass: GPUPass
        /// The target's size in the points `transform` maps to.
        var pointSize: CGSize
        var pixelsPerPoint: (x: CGFloat, y: CGFloat)

        var savedTransform: CATransform3D
        var savedClippingRect: CGRect?
        var savedMask: (image: CGImage, frame: CGRect)?

        /// The first of the frame's vertices recorded into this pass.
        var firstVertex = 0
    }

    init(device: GPUDevice) {
        self.device = device
    }

    var current: PassRecording {
        get { passes[passes.count - 1] }
        set { passes[passes.count - 1] = newValue }
    }

    var pixelsPerPoint: (x: CGFloat, y: CGFloat) { current.pixelsPerPoint }

    /// Starts a frame into the screen, which shows `pointSize` points.
    ///
    /// Returns false while the device has no screen to draw into.
    func beginFrame(pointSize: CGSize) -> Bool {
        guard let screenPixels = device.screenPixelSize, pointSize.width > 0, pointSize.height > 0 else {
            return false
        }

        frame = GPUFrame()
        groupTexturesInUse = 0
        transform = CATransform3DIdentity
        clippingRect = nil
        mask = nil

        let pixelsPerPoint = (
            CGFloat(screenPixels.width) / pointSize.width,
            CGFloat(screenPixels.height) / pointSize.height
        )

        let screen = PassRecording(
            pass: GPUPass(target: nil),
            pointSize: pointSize,
            pixelsPerPoint: pixelsPerPoint,
            savedTransform: transform,
            savedClippingRect: nil,
            savedMask: nil
        )

        passes = [screen]
        return true
    }

    /// Draws the recorded frame. Returns false when the screen could not be drawn.
    func endFrame() -> Bool {
        guard let screen = passes.popLast() else {
            return false
        }

        frame.passes.append(screen.pass)
        collapseQuadsCoveredByLaterOpaqueRectangles(in: screen)

        defer { frame = GPUFrame() }
        return device.draw(frame)
    }
}
