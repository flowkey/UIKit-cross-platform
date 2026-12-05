#if os(macOS)
internal import GPUCoreMetal
import QuartzCore
import class AppKit.NSView

extension GPU {
    static func makeDevice() -> MetalDevice? {
        MetalDevice()
    }

    /// Makes `view`'s backing layer the screen's surface.
    static func attachScreen(to view: NSView, scale: CGFloat) {
        screenSurface = device?.makeLayer(backing: view, scale: scale)
    }
}
#endif
