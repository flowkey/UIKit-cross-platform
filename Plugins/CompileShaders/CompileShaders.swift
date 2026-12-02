import Foundation
import PackagePlugin

/// Compiles each shader pair in `Shaders` (`<name>.vert` and `<name>.frag`) to SPIR-V with `glslc`, into a `Vulkan<Name>Shaders`
/// enum. Without `glslc` it compiles nothing, which only the Vulkan backends (Android, and MoltenVK on a Mac) miss.
@main
struct CompileShaders: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let shaders = context.package.directoryURL.appending(path: "Shaders")
        guard let glslc = Self.glslc() else {
            Diagnostics.warning("glslc wasn't found (set GLSLC, ANDROID_NDK_HOME or VULKAN_SDK): the Vulkan shaders aren't compiled")
            return []
        }
        let validator = glslc.deletingLastPathComponent().appending(path: "spirv-val")
        let tool = try context.tool(named: "CompileShadersTool").url
        let names = try FileManager.default.contentsOfDirectory(atPath: shaders.path(percentEncoded: false))
            .filter { $0.hasSuffix(".vert") }
            .map { String($0.dropLast(".vert".count)) }
            .sorted()
        return names.map { name in
            let vertex = shaders.appending(path: "\(name).vert"), fragment = shaders.appending(path: "\(name).frag")
            let typeName = "Vulkan\(name.prefix(1).uppercased())\(name.dropFirst())Shaders"
            let output = context.pluginWorkDirectoryURL.appending(path: "\(typeName).swift")
            let hasValidator = FileManager.default.isExecutableFile(atPath: validator.path(percentEncoded: false))
            return .buildCommand(
                displayName: "Compiling the \(name) shaders to SPIR-V",
                executable: tool,
                arguments: [
                    typeName, output.path(percentEncoded: false), glslc.path(percentEncoded: false),
                    hasValidator ? validator.path(percentEncoded: false) : "",
                    vertex.path(percentEncoded: false), fragment.path(percentEncoded: false),
                ],
                inputFiles: [vertex, fragment],
                outputFiles: [output]
            )
        }
    }

    /// `GLSLC`, else the newest NDK's or the Vulkan SDK's, else one on the `PATH`.
    private static func glslc() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let fileManager = FileManager.default
        if let path = environment["GLSLC"] { return URL(filePath: path) }

        func subdirectories(of directory: URL) -> [URL] {
            let names = (try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
            return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { directory.appending(path: $0) }
        }
        let sdks = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]].compactMap { $0 }.map { URL(filePath: $0) }
            + [fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Android/sdk")]
        let ndks = ["ANDROID_NDK_HOME", "ANDROID_NDK_PATH", "ANDROID_NDK_ROOT"].compactMap { environment[$0] }.map { URL(filePath: $0) }
            + sdks.flatMap { subdirectories(of: $0.appending(path: "ndk")) }
        let candidates = ndks.flatMap { subdirectories(of: $0.appending(path: "shader-tools")).map { $0.appending(path: "glslc") } }
            + [environment["VULKAN_SDK"]].compactMap { $0 }.map { URL(filePath: $0).appending(path: "bin/glslc") }
            + (environment["PATH"] ?? "").split(separator: ":").map { URL(filePath: String($0)).appending(path: "glslc") }
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }
}
