internal import GPUCore

/// What a `GPURenderer` draws its frames on.
///
/// The app draws on the window's surface, and tests record the frames instead.
@MainActor
struct GPUScreen {
    /// The screen's size in pixels. Nil while there is nothing to draw into.
    var pixelSize: () -> GPUPixelSize?
    /// Draws and presents the frame. False when the screen could not be drawn, so the caller draws it again later.
    var draw: (_ frame: GPUFrame) -> Bool
}

extension GPUScreen {
    /// The window's surface in `GPU.screenSurface`, drawn by `encoder`.
    static func window(drawnBy encoder: GPUFrameEncoder) -> GPUScreen {
        GPUScreen(
            pixelSize: {
                guard let surface = GPU.screenSurface else {
                    return nil
                }

                return encoder.device.pixelSize(of: surface)
            },
            draw: { frame in
                guard let surface = GPU.screenSurface, let size = encoder.device.pixelSize(of: surface) else {
                    return false
                }

                return encoder.draw(frame, into: surface, size: size)
            }
        )
    }
}
