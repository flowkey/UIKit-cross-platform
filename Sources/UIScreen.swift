//
//  UIScreen.swift
//  UIKit
//
//  Created by Chris on 08.08.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

internal import SDL

extension SDLWindowFlags: @retroactive OptionSet {}

public extension UIScreen {
    @MainActor
    internal(set) static var main: UIScreen! {
        didSet {
            CALayer.layerTreeIsDirty = true
            if let scale = main?.scale {
                lastKnownScreenScale = scale
            }
        }
    }

    /// The last active screen's scale, kept so callers can fall back to it while `UIScreen.main` is
    /// briefly nil (teardown/reinit). `nil` only before any screen has ever existed.
    @MainActor
    internal(set) static var lastKnownScreenScale: CGFloat?
}

@MainActor
public final class UIScreen {
    /// Nil for a screen that draws nothing (tests).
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
        self.maxTextureSize = CGFloat(renderer?.device.maxTextureSize ?? 16384)
    }

    convenience init() {
        guard UIScreen.main == nil else {
            // This is a problem because it means something else in the logic is probably incorrect
            // For example, if you are restarting the app, you should ensure the previous app is fully deinited first
            fatalError("Tried to reinit UIScreen.main when there is already a screen inited")
        }

        SDL_Init(SDL_INIT_VIDEO | SDL_INIT_EVENTS)

        #if os(Android)
        // The window is the whole screen, in pixels.
        let androidScreenDimension = getAndroidScreenDimension()
        let options: SDLWindowFlags = SDL_WINDOW_FULLSCREEN
        var size = CGSize(width: androidScreenDimension.width, height: androidScreenDimension.height)
        #else
        var size = CGSize.pixel7Pro.landscape
        let options: SDLWindowFlags = [SDL_WINDOW_ALLOW_HIGHDPI, SDL_WINDOW_RESIZABLE]
        #endif

        guard let window = __SDL_CreateWindow("", 0, 0, Int32(size.width), Int32(size.height), options.rawValue) else {
            print(SDLError())
            fatalError("SDL_CreateWindow failed")
        }
        guard let device = GPU.device else { fatalError("No GPU device") }

        #if os(Android)
        // Snap bounds to whole points and back-derive `scale` so `bounds.width * scale == physical_width` exactly — otherwise a
        // fractional density (e.g. 2.125) leaves the rightmost physical column un-rasterised.
        let densityScale = androidScreenDimension.scale
        let pointWidth = (size.width / densityScale).rounded()
        let pointHeight = (size.height / densityScale).rounded()
        let scale = size.width / pointWidth
        size = CGSize(width: pointWidth, height: pointHeight)
        // The window's surface reaches the device from the SurfaceView (`onNativeSurfaceReady`).
        #else
        let nsWindow = Self.nsWindow(of: window)
        let scale = nsWindow.backingScaleFactor
        if let contentView = nsWindow.contentView {
            (device as? MetalGPUDevice)?.attach(to: contentView, scale: scale)
            #if canImport(VulkanCore)
            (device as? VulkanGPUDevice)?.attach(to: contentView, scale: scale)
            #endif
        }
        #endif

        if size == .zero {
            preconditionFailure("You need window dimensions to run")
        }

        self.init(window: window, renderer: GPURenderer(device: device), bounds: CGRect(origin: .zero, size: size), scale: scale)
    }

    deinit {
        let window = self.window
        MainActor.assumeIsolated {
            UIView.completePendingAnimations()
            UIView.layersWithAnimations.removeAll()
            UIView.currentAnimationPrototype = nil
            UIEvent.activeEvents.removeAll()
            FontRenderer.cleanupSession()
            #if os(macOS)
            (GPU.device as? MetalGPUDevice)?.detachScreen()
            #if canImport(VulkanCore)
            (GPU.device as? VulkanGPUDevice)?.detachScreen()
            #endif
            #endif
        }
        if let window { SDL_DestroyWindow(window) }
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

#if os(macOS)
import class AppKit.NSWindow
extension UIScreen {
    static func nsWindow(of window: OpaquePointer) -> NSWindow {
        var info = SDL_SysWMinfo()
        var version = SDL_version()
        SDL_GetVersion(&version)
        info.version.major = version.major
        info.version.minor = version.minor
        info.version.patch = version.patch
        SDL_GetWindowWMInfo(window, &info)
        return info.info.cocoa.window.takeUnretainedValue()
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
    else { return(0, 0, 2) }

    return (CGFloat(width), CGFloat(height), CGFloat(scale))
}
#endif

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

@MainActor
extension CGSize {
    // smartphones:
    nonisolated static let samsungGalaxyJ5 = CGSize(width: 1280 / 2.0, height: 720 / 2.0)
    nonisolated static let samsungGalaxyS5 = CGSize(width: 1920 / 3.0, height: 1080 / 3.0)
    nonisolated static let samsungGalaxyS7 = CGSize(width: 2560 / 4.0, height: 1440 / 4.0) // 1080p 1.5x Retina
    nonisolated static let samsungGalaxyS8 = CGSize(width: 2960 / 4.0, height: 1440 / 4.0)
    // Roughly the Pixel 7 Pro logical viewport, but as clean 8-aligned integers: a fractional/odd
    // render-target width misaligns the video texture pitch (diagonal-stripe artefacts).
    nonisolated static let pixel7Pro = CGSize(width: 896, height: 416)

    // tablets:
    nonisolated static let nexus9 = CGSize(width: 2048 / 2.0, height: 1536 / 2.0)
    nonisolated static let huaweiM3lite = CGSize(width: 1920 / 2.0, height: 1200 / 2.0)
    nonisolated static let samsungGalaxyTabS_T800 = CGSize(width: 2560 / 2.0, height: 1600 / 2.0)
    nonisolated static let samsungGalaxyTab10 = CGSize(width: 1280 / 1.0, height: 800 / 1.0)
    nonisolated static let samsungGalaxyTabA_T380 = CGSize(width: 1280 / 1.0, height: 800 / 1.0)
    nonisolated static let samsungGalaxyTabA_T580 = CGSize(width: 1920 / 1.0, height: 1200 / 1.0)

    // change orientation if needed
    var landscape: CGSize {
        if self.width >= self.height {
            return self
        } else {
            return CGSize(width: self.height, height: self.width)
        }
    }

    var portrait: CGSize {
        if self.width <= self.height {
            return self
        } else {
            return CGSize(width: self.height, height: self.width)
        }
    }
}
