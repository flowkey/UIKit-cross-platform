import Foundation

// A separate target linked only on macOS, since SwiftPM's Bundle.module imports Foundation (Android ships these as APK assets)
public enum UIKitResources {
    public static let bundle = Bundle.module
}
