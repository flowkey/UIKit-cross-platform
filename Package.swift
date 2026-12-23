// swift-tools-version:6.0
import PackageDescription

let buildForAndroid = Context.environment["ANDROID_BUILD"].flatMap(Bool.init) ?? false

let package = Package(
    name: "UIKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "UIKit", targets: ["UIKit"]),
        .library(name: "UIKitTest", targets: ["UIKitTest"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SwiftAndroid/swift-jni", from: "3.0.0"),
        .package(path: "./SDL"),
        .package(url: "https://github.com/flowkey/GPUCore.git", exact: "0.2.0"),
    ],
    targets: [
        .target(
            name: "UIKit",
            dependencies: [
                .product(name: "SDL", package: "SDL"),
                .product(name: "JNI", package: "swift-jni", condition: .when(platforms: [.android])),
                .target(name: "UIKit_C_API", condition: .when(platforms: [.android])),
                .product(name: "GPUCore", package: "GPUCore"),
                .product(name: "GPUCoreMetal", package: "GPUCore", condition: .when(platforms: [.macOS])),
                .product(name: "GPUCoreVulkan", package: "GPUCore", condition: .when(platforms: [.android])),
                .target(name: "CAndroidMedia", condition: .when(platforms: [.android])),
            ],
            path: "Sources",
            exclude: ["Mac-Info.plist"],
            swiftSettings: [
                .interoperabilityMode(.Cxx, .when(platforms: [.android])),
                // Imports C pointer parameters annotated with __counted_by as Span.
                .enableExperimentalFeature("SafeInteropWrappers"),
            ],
            linkerSettings: [.linkedLibrary("android", .when(platforms: [.android]))],
            // A build tool plugin can't be conditioned on the platform yet (SE-0542), and only Android draws with Vulkan
            plugins: buildForAndroid ? [.plugin(name: "CompileShaders", package: "GPUCore")] : []
        ),
        .testTarget(
            name: "UIKitAndroidTests",
            dependencies: [
                "UIKit",
                .target(name: "CAndroidMedia", condition: .when(platforms: [.android])),
            ],
            path: "UIKitAndroidTests",
            exclude: ["Media"],
            swiftSettings: [.interoperabilityMode(.Cxx, .when(platforms: [.android]))],
            // SDL and JNI both define `JNI_OnLoad`. An app links one from the static library, and a test links both.
            linkerSettings: [.unsafeFlags(["-Xlinker", "--allow-multiple-definition"], .when(platforms: [.android]))]
        ),
        .target(name: "UIKit_C_API", path: "UIKit_C_API"),
        .target(
            name: "UIKitTest",
            dependencies: ["UIKit"],
            path: "UIKitTest",
            swiftSettings: [.interoperabilityMode(.Cxx, .when(platforms: [.android]))]
        ),
        .target(
            name: "CAndroidMedia",
            path: "CAndroidMedia",
            linkerSettings: [
                .linkedLibrary("mediandk", .when(platforms: [.android])),
                .linkedLibrary("aaudio", .when(platforms: [.android])),
                .linkedLibrary("nativewindow", .when(platforms: [.android])),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
