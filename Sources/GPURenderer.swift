internal import GPUCore

/// Records what the layer tree draws in a frame (`GPUFrame`) and hands it to the screen.
///
/// Positions go through the current `transform`, from layer coordinates to the target's points, and then through an
/// orthographic projection onto the target. The shader evaluates shapes and masks in layer coordinates.
@MainActor
final class GPURenderer {
    let device: GPUPlatformDevice
    let screen: GPUScreen

    /// Layer coordinates to the target's points.
    var transform = CATransform3DIdentity
    /// In the target's points. Nil draws everywhere.
    var clippingRect: CGRect?
    /// The image whose alpha multiplies what is drawn, and its frame in layer coordinates.
    var mask: (image: CGImage, frame: CGRect)?

    var frame = GPUFrame()
    /// The pass being recorded.
    var current = PassRecording.screen(pointSize: .zero, pixelsPerPoint: (1, 1))
    /// The passes `current` interrupted, the one it returns to last.
    var interruptedPasses: [PassRecording] = []

    /// Offscreen textures for group opacity, reused across frames. Each group in a frame gets its own.
    var groupTextures: [GPUPlatformDevice.Texture] = []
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
        var firstVertex: Int

        static func screen(pointSize: CGSize, pixelsPerPoint: (x: CGFloat, y: CGFloat)) -> PassRecording {
            PassRecording(
                pass: GPUPass(target: nil, area: nil, batches: []),
                pointSize: pointSize,
                pixelsPerPoint: pixelsPerPoint,
                savedTransform: CATransform3DIdentity,
                savedClippingRect: nil,
                savedMask: nil,
                firstVertex: 0
            )
        }
    }

    init(device: GPUPlatformDevice, screen: GPUScreen) {
        self.device = device
        self.screen = screen
    }

    var pixelsPerPoint: (x: CGFloat, y: CGFloat) { current.pixelsPerPoint }

    /// Starts a frame into the screen, which shows `pointSize` points.
    ///
    /// Returns false while the screen has nothing to draw into.
    func beginFrame(pointSize: CGSize) -> Bool {
        guard let screenPixels = screen.pixelSize(), pointSize.width > 0, pointSize.height > 0 else {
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

        current = .screen(pointSize: pointSize, pixelsPerPoint: pixelsPerPoint)
        interruptedPasses = []
        return true
    }

    /// Draws the recorded frame. Returns false when the screen could not be drawn.
    func endFrame() -> Bool {
        frame.passes.append(current.pass)
        collapseQuadsCoveredByLaterOpaqueRectangles(in: current)

        defer {
            frame = GPUFrame()
            current.pass.batches = []
        }

        return screen.draw(frame)
    }

    /// Records into `recording` until `endPass`.
    func beginPass(_ recording: PassRecording) {
        interruptedPasses.append(current)
        current = recording
    }

    /// Returns the recorded pass and goes back to the one it interrupted. Nil when no pass was begun.
    func endPass() -> PassRecording? {
        guard let interrupted = interruptedPasses.popLast() else {
            return nil
        }

        defer { current = interrupted }
        return current
    }
}
