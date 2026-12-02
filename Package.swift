// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "UIKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "UIKit", targets: ["UIKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/SwiftAndroid/swift-jni", from: "3.0.0"),
        .package(path: "./SDL"),
        .package(url: "https://github.com/flowkey/GPUCore.git", branch: "uikit-renderer"),
    ],
    targets: [
        .target(
            name: "UIKit",
            dependencies: [
                .product(name: "SDL", package: "SDL"),
                .product(name: "JNI", package: "swift-jni", condition: .when(platforms: [.android])),
                .target(name: "UIKit_C_API", condition: .when(platforms: [.android])),
                .target(name: "CAndroidMedia", condition: .when(platforms: [.android])),
                // Vulkan draws on Android, and on a Mac through MoltenVK with UIKIT_GPU=vulkan; Metal is the Mac's default.
                .product(name: "VulkanCore", package: "GPUCore", condition: .when(platforms: [.android, .macOS])),
            ],
            path: "Sources",
            exclude: ["Mac-Info.plist"],
            swiftSettings: [.interoperabilityMode(.Cxx, .when(platforms: [.android]))],
            linkerSettings: [.linkedLibrary("android", .when(platforms: [.android]))],
            plugins: [.plugin(name: "CompileShaders")]
        ),
        .plugin(name: "CompileShaders", capability: .buildTool(), dependencies: ["CompileShadersTool"], path: "Plugins/CompileShaders"),
        .executableTarget(name: "CompileShadersTool", path: "Tools/CompileShaders"),
        .target(name: "UIKit_C_API", path: "UIKit_C_API"),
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
    swiftLanguageModes: [.v5]
)
