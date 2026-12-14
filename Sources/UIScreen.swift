internal import SDL

extension SDLWindowFlags: @retroactive OptionSet {}

public extension UIScreen {
    /// Made on first use and kept for the life of the process.
    ///
    /// As on iOS, apps come and go but the screen stays.
    @MainActor
    internal(set) static var main: UIScreen {
        get {
            if let mainScreen {
                return mainScreen
            }

            let screen = UIScreen()
            mainScreen = screen
            return screen
        }
        set {
            mainScreen = newValue
            CALayer.layerTreeIsDirty = true
        }
    }
}

@MainActor
public final class UIScreen {
    fileprivate static var mainScreen: UIScreen?

    /// Nil for a screen that draws nothing, as in tests.
    let renderer: GPURenderer?
    private let window: OpaquePointer?

    public var bounds: CGRect
    nonisolated public let scale: CGFloat

    /// The largest texture side the GPU takes. Callers rastering their own images have to respect it themselves.
    nonisolated public let maxTextureSize: CGFloat

    private init(window: OpaquePointer?, renderer: GPURenderer?, bounds: CGRect, scale: CGFloat) {
        self.window = window
        self.renderer = renderer
        self.bounds = bounds
        self.scale = scale
        self.maxTextureSize = CGFloat(renderer?.device.maximumTextureSize ?? 16384)
    }

    /// The screen of the app's window.
    ///
    /// Without a window or GPU device it draws nothing. The app still runs, and the error is logged.
    convenience init() {
        SDL_Init(SDL_INIT_VIDEO | SDL_INIT_EVENTS)

        let window: ScreenWindow
        do {
            window = try ScreenWindow()
        } catch {
            print("The screen draws nothing: \(error)")
            self.init(window: nil, renderer: nil, bounds: .zero, scale: ScreenWindow.fallbackScale)
            return
        }

        guard let device = GPU.device, let encoder = GPUFrameEncoder(device: device) else {
            print("The screen draws nothing: \(UIScreenError.noGPUDevice)")
            self.init(window: window.handle, renderer: nil, bounds: window.bounds, scale: window.scale)
            return
        }

        #if os(macOS)
        // On Android the window's surface comes from the SurfaceView, in `onNativeSurfaceReady`.
        if let contentView = Self.nsWindow(of: window.handle)?.contentView {
            GPU.attachScreen(to: contentView, scale: window.scale)
        }
        #endif

        self.init(
            window: window.handle,
            renderer: GPURenderer(device: device, screen: .window(drawnBy: encoder)),
            bounds: window.bounds,
            scale: window.scale
        )
    }

    isolated deinit {
        // On Android the surface belongs to the SurfaceView, which lets go of it in `onNativeSurfaceLost`.
        #if os(macOS)
        GPU.releaseScreenSurface()
        #endif

        if let window {
            SDL_DestroyWindow(window)
        }
    }
}

// XXX: This can be removed entirely when the new touch handling for Android lands
extension UIScreen {
    func absolutePointInOwnCoordinates(x inputX: CGFloat, y inputY: CGFloat) -> CGPoint {
        #if os(macOS)
        // Here SDL scales our touch events for us, which means we need a special case for it:
        return CGPoint(x: inputX, y: inputY)
        #else
        // On all other platforms, we scale the touch events to the screen size manually:
        return CGPoint(x: inputX / scale, y: inputY / scale)
        #endif
    }
}

@MainActor
extension UIScreen {
    /// Used in tests only and doesn't actually render anything
    static func dummyScreen(
        bounds: CGRect = CGRect(origin: .zero, size: .samsungGalaxyTab10),
        scale: CGFloat
    ) -> UIScreen {
        return UIScreen(window: nil, renderer: nil, bounds: bounds, scale: scale)
    }
}
