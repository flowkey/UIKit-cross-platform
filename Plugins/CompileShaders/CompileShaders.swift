import Foundation
import PackagePlugin

/// Compiles each shader pair in `Shaders` to SPIR-V with `glslc`, into a `Vulkan<Name>Shaders` enum.
///
/// A pair is `<name>.vert` and `<name>.frag`. Without `glslc` the plugin compiles nothing, which only Android's Vulkan
/// backend misses.
@main
struct CompileShaders: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        guard let glslc = Self.glslc() else {
            let hint = "Set GLSLC, ANDROID_NDK_HOME or VULKAN_SDK."
            Diagnostics.warning("glslc wasn't found, so the Vulkan shaders aren't compiled. \(hint)")
            return []
        }

        let shaders = context.package.directoryURL.appending(path: "Shaders")
        let validator = glslc.deletingLastPathComponent().appending(path: "spirv-val")
        let hasValidator = FileManager.default.isExecutableFile(atPath: validator.path(percentEncoded: false))
        let tool = try context.tool(named: "CompileShadersTool").url

        let fileNames = try FileManager.default.contentsOfDirectory(atPath: shaders.path(percentEncoded: false))
        let vertexFileNames = fileNames.filter { $0.hasSuffix(".vert") }
        let names = vertexFileNames.map { String($0.dropLast(".vert".count)) }.sorted()

        return names.map { name in
            let vertex = shaders.appending(path: "\(name).vert")
            let fragment = shaders.appending(path: "\(name).frag")
            let typeName = "Vulkan\(name.prefix(1).uppercased())\(name.dropFirst())Shaders"
            let output = context.pluginWorkDirectoryURL.appending(path: "\(typeName).swift")

            return .buildCommand(
                displayName: "Compiling the \(name) shaders to SPIR-V",
                executable: tool,
                arguments: [
                    typeName,
                    output.path(percentEncoded: false),
                    glslc.path(percentEncoded: false),
                    hasValidator ? validator.path(percentEncoded: false) : "",
                    vertex.path(percentEncoded: false),
                    fragment.path(percentEncoded: false),
                ],
                inputFiles: [vertex, fragment],
                outputFiles: [output]
            )
        }
    }

    /// `GLSLC`, else the newest NDK's, else the Vulkan SDK's, else one on the `PATH`.
    private static func glslc() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["GLSLC"] {
            return URL(filePath: path)
        }

        let ndkCandidates = ndkDirectories(environment: environment).flatMap { glslcCandidates(inNDK: $0) }
        let vulkanSDKCandidates = glslcCandidates(inVulkanSDK: environment["VULKAN_SDK"])
        let pathCandidates = glslcCandidates(inPath: environment["PATH"])
        let candidates = ndkCandidates + vulkanSDKCandidates + pathCandidates
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }

    /// The Android SDKs named by the environment, then the default one in the user's Library.
    private static func androidSDKDirectories(environment: [String: String]) -> [URL] {
        let configured = ["ANDROID_HOME", "ANDROID_SDK_ROOT"].compactMap { environment[$0] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return configured.map { URL(filePath: $0) } + [home.appending(path: "Library/Android/sdk")]
    }

    /// The NDKs named by the environment, then every NDK in each Android SDK, newest first.
    private static func ndkDirectories(environment: [String: String]) -> [URL] {
        let configured = ["ANDROID_NDK_HOME", "ANDROID_NDK_PATH", "ANDROID_NDK_ROOT"].compactMap { environment[$0] }
        let sdks = androidSDKDirectories(environment: environment)
        let installed = sdks.flatMap { subdirectoriesNewestFirst(of: $0.appending(path: "ndk")) }
        return configured.map { URL(filePath: $0) } + installed
    }

    /// `glslc` in each of the NDK's shader tool directories, newest first.
    private static func glslcCandidates(inNDK ndk: URL) -> [URL] {
        let toolDirectories = subdirectoriesNewestFirst(of: ndk.appending(path: "shader-tools"))
        return toolDirectories.map { $0.appending(path: "glslc") }
    }

    private static func glslcCandidates(inVulkanSDK vulkanSDK: String?) -> [URL] {
        guard let vulkanSDK else {
            return []
        }

        return [URL(filePath: vulkanSDK).appending(path: "bin/glslc")]
    }

    private static func glslcCandidates(inPath path: String?) -> [URL] {
        let directories = (path ?? "").split(separator: ":")
        return directories.map { URL(filePath: String($0)).appending(path: "glslc") }
    }

    /// The directory's subdirectories, sorted by their names' version numbers, highest first.
    private static func subdirectoriesNewestFirst(of directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        let sortedNames = names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return sortedNames.map { directory.appending(path: $0) }
    }
}
