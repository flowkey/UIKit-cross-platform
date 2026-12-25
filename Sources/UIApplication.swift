internal import SDL
import Dispatch

#if canImport(UIKit_C_API)
@_exported import UIKit_C_API
#endif

@MainActor
open class UIApplication {
    public static var shared: UIApplication! // set via UIApplicationMain(_:_:_:_:)

    open internal(set) var delegate: UIApplicationDelegate?

    #if os(Android)
    open var isIdleTimerDisabled = false {
        didSet {
            guard
                let activity = try? jni.call("getContext", on: getSDLView(), returningObjectType: "android.content.Context"),
                let window = try? jni.call("getWindow", on: activity, returningObjectType: "android.view.Window")
            else { return }

            let FLAG_KEEP_SCREEN_ON: JavaInt = 128
            try? jni.call(
                isIdleTimerDisabled ? "addFlags" : "clearFlags",
                on: window,
                arguments: [FLAG_KEEP_SCREEN_ON]
            )
        }
    }
    #else
    open var isIdleTimerDisabled = false
    #endif

    open func sendEvent(_ event: UIEvent) {
        event.allTouches?.forEach { touch in touch.window = keyWindow }
        keyWindow?.sendEvent(event)
    }

    open weak var keyWindow: UIWindow? {
        didSet { keyWindow?.frame = UIScreen.main.bounds }
    }

    /// Currently not implemented but could be useful for Android
    open var statusBarStyle = UIStatusBarStyle.`default`

    // Useful in future: ?
    // open var preferredContentSizeCategory: UIContentSizeCategory { get }

    public required init() {
        UIFont.loadSystemFonts()
    }

    isolated deinit {
        UIView.completePendingAnimations()
        UIView.layersWithAnimations.removeAll()
        UIView.completionsForNextFrame.removeAll()
        UIView.currentAnimationPrototype = nil

        UIEvent.activeEvents.removeAll()
        FontRenderer.cleanupSession()
        UIFont.clearCachedFontFiles()
        DisplayLink.activeDisplayLinks.removeAll()
    }
}


internal import SDL

extension UIApplication {
    func handleSDLQuit() {
        delegate?.applicationWillTerminate(self)
        UIApplication.shared = nil
        #if os(Android)
        try? jni.call("removeCallbacks", on: getSDLView())
        #elseif os(macOS)
        exit(0)
        #endif
    }
}

public enum UIStatusBarStyle {
    case `default`, lightContent
}


#if os(Android)
import Android
import JNI

@_silgen_name("_dispatch_main_queue_callback_4CF")
private func drainDispatchMainQueue(_ message: UnsafeMutableRawPointer?)

/// The eventfd libdispatch signals whenever the main queue has work, which includes the main actor's work.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
private func dispatchMainQueueEventFileDescriptor() -> Int32

@_cdecl("Java_org_libsdl_app_SDLActivity_nativeMainQueueFileDescriptor")
public func nativeMainQueueFileDescriptor(env: UnsafeMutablePointer<JNIEnv>?, javaClass: JavaObject?) -> JavaInt {
    JavaInt(dispatchMainQueueEventFileDescriptor())
}

/// Called by the UI thread's looper whenever the main queue has work, as a CFRunLoop does on Apple platforms.
@_cdecl("Java_org_libsdl_app_SDLActivity_nativeDrainMainQueue")
public func nativeDrainMainQueue(env: UnsafeMutablePointer<JNIEnv>?, javaClass: JavaObject?) {
    var signalCount: UInt64 = 0
    _ = read(dispatchMainQueueEventFileDescriptor(), &signalCount, MemoryLayout<UInt64>.size)
    drainDispatchMainQueue(nil)
}

@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_nativeProcessEventsAndRender")
public func nativeProcessEventsAndRender(env: UnsafeMutablePointer<JNIEnv>?, view: JavaObject?) {
    let frameTime = Timer()
    UIApplication.shared?.handleEventsIfNeeded()
    if let keyWindow = UIApplication.shared?.keyWindow {
        UIScreen.main.render(window: keyWindow, atTime: frameTime)
    }
}
#endif
