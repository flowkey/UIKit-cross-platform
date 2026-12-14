internal import SDL

enum UIScreenError: Error, CustomStringConvertible {
    /// Android reported no screen size, so the window's points can't be worked out.
    case unknownScreenSize
    case windowFailed(SDLError)
    case noGPUDevice

    var description: String {
        switch self {
        case .unknownScreenSize: "the screen's size is unknown"
        case .windowFailed(let error): "SDL_CreateWindow failed: \(error)"
        case .noGPUDevice: "there is no GPU device"
        }
    }
}

/// The SDL window a screen shows, with its size in points and its pixels per point.
@MainActor
struct ScreenWindow {
    /// The scale of a screen without a window, as of the devices the app runs on most.
    nonisolated static let fallbackScale: CGFloat = 2

    let handle: OpaquePointer
    let bounds: CGRect
    let scale: CGFloat

    init() throws(UIScreenError) {
        #if os(Android)
        // The window is the whole screen, in pixels.
        let androidScreenDimension = getAndroidScreenDimension()
        let options: SDLWindowFlags = SDL_WINDOW_FULLSCREEN
        let pixelSize = CGSize(width: androidScreenDimension.width, height: androidScreenDimension.height)

        // Bounds snap to whole points and `scale` is derived back from them.
        // Then `bounds.width * scale` is the physical width exactly, and a fractional density such as 2.125 doesn't
        // leave the rightmost physical column unrasterized.
        let densityScale = androidScreenDimension.scale
        let pointWidth = (pixelSize.width / densityScale).rounded()
        let pointHeight = (pixelSize.height / densityScale).rounded()
        guard pointWidth > 0, pointHeight > 0 else {
            throw .unknownScreenSize
        }

        let windowSize = pixelSize
        let pointSize = CGSize(width: pointWidth, height: pointHeight)
        #else
        let windowSize = CGSize.pixel7Pro.landscape
        let options: SDLWindowFlags = [SDL_WINDOW_ALLOW_HIGHDPI, SDL_WINDOW_RESIZABLE]
        let pointSize = windowSize
        #endif

        let width = Int32(clamping: windowSize.width)
        let height = Int32(clamping: windowSize.height)
        guard let handle = __SDL_CreateWindow("", 0, 0, width, height, options.rawValue) else {
            throw .windowFailed(SDLError())
        }

        self.handle = handle
        self.bounds = CGRect(origin: .zero, size: pointSize)

        #if os(Android)
        self.scale = pixelSize.width / pointWidth
        #else
        if let nsWindow = UIScreen.nsWindow(of: handle) {
            self.scale = nsWindow.backingScaleFactor
        } else {
            self.scale = Self.fallbackScale
        }
        #endif
    }
}

#if os(macOS)
import class AppKit.NSWindow

extension UIScreen {
    /// Nil when SDL can't tell which Cocoa window it made.
    static func nsWindow(of window: OpaquePointer) -> NSWindow? {
        var version = SDL_version()
        SDL_GetVersion(&version)

        var info = SDL_SysWMinfo()
        info.version.major = version.major
        info.version.minor = version.minor
        info.version.patch = version.patch
        guard SDL_GetWindowWMInfo(window, &info) == .true else {
            return nil
        }

        return info.info.cocoa.window?.takeUnretainedValue()
    }
}
#endif

#if os(Android)
import JNI

fileprivate func getAndroidScreenDimension() -> (width: CGFloat, height: CGFloat, scale: CGFloat) {
    guard
        let dimension = try? jni.call(
            "getScreenDimension",
            on: getSDLView(),
            returningObjectType: "org.libsdl.app.ScreenDimension"
        ),
        let width: JavaFloat = try? jni.GetField("width", from: dimension),
        let height: JavaFloat = try? jni.GetField("height", from: dimension),
        let scale: JavaFloat = try? jni.GetField("scale", from: dimension)
    else {
        return (0, 0, ScreenWindow.fallbackScale)
    }

    return (CGFloat(width), CGFloat(height), CGFloat(scale))
}
#endif
