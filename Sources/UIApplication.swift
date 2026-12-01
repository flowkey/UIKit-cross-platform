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

/// The eventfd libdispatch signals whenever the main queue (and so the main actor) has work.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
private func dispatchMainQueueEventFileDescriptor() -> Int32

@_silgen_name("ALooper_forThread")
private func ALooper_forThread() -> OpaquePointer?

@_silgen_name("ALooper_addFd")
private func ALooper_addFd(
    _ looper: OpaquePointer, _ fileDescriptor: Int32, _ ident: Int32, _ events: Int32,
    _ callback: @convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Int32, _ data: UnsafeMutableRawPointer?
) -> Int32

private let ALOOPER_POLL_CALLBACK: Int32 = -2
private let ALOOPER_EVENT_INPUT: Int32 = 1
@MainActor private var mainQueueRunsOnLooper = false

/// Runs the main queue from the UI thread's looper whenever work arrives, as a CFRunLoop does on Apple platforms, rather
/// than only when a frame is drawn. Called on the UI thread, which is the process's main thread.
@MainActor
func runMainQueueOnLooper() {
    guard !mainQueueRunsOnLooper, let looper = ALooper_forThread() else { return }
    mainQueueRunsOnLooper = true
    _ = ALooper_addFd(looper, dispatchMainQueueEventFileDescriptor(), ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT, { fileDescriptor, _, _ in
        var signalCount: UInt64 = 0
        _ = read(fileDescriptor, &signalCount, MemoryLayout<UInt64>.size)
        drainDispatchMainQueue(nil)
        return 1
    }, nil)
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
