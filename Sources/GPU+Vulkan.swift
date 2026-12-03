#if os(Android)
internal import GPUCoreVulkan
import JNI

extension GPU {
    static func makeDevice() -> VulkanDevice? {
        guard let context = try? VulkanContext(options: .fromEnvironment(surfaces: true)) else {
            return nil
        }

        return VulkanDevice(context: context)
    }
}

@_silgen_name("ANativeWindow_fromSurface")
private func ANativeWindow_fromSurface(
    _ environment: UnsafeMutablePointer<JNIEnv>,
    _ surface: JavaObject
) -> UnsafeMutableRawPointer?

@_silgen_name("ANativeWindow_release")
func ANativeWindow_release(_ window: UnsafeMutableRawPointer)

/// The SurfaceView's surface is ready or changed, and the screen is drawn on it from now on.
///
/// The screen's surface keeps the window's reference until `GPU.releaseScreenSurface` lets go of both.
@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_onNativeSurfaceReady")
public func onNativeSurfaceReady(
    environment: UnsafeMutablePointer<JNIEnv>,
    view: JavaObject,
    surface: JavaObject
) {
    guard let device = GPU.device, let window = ANativeWindow_fromSurface(environment, surface) else {
        return
    }

    if GPU.screenSurface?.window == window {
        // The same window, perhaps resized. The next frame compares its size with the drawables'.
        ANativeWindow_release(window)
        CALayer.layerTreeIsDirty = true
        return
    }

    GPU.releaseScreenSurface()
    guard let screenSurface = VulkanSurface.makeAndroid(context: device.context, window: window) else {
        ANativeWindow_release(window)
        return
    }

    GPU.screenSurface = screenSurface
}

/// The surface is going away. Everything drawn on it is finished and let go of before this returns.
@MainActor
@_cdecl("Java_org_libsdl_app_SDLActivity_onNativeSurfaceLost")
public func onNativeSurfaceLost(environment: UnsafeMutablePointer<JNIEnv>, view: JavaObject) {
    GPU.releaseScreenSurface()
}
#endif
