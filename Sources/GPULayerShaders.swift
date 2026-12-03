internal import GPUCore
#if os(macOS)
internal import GPUCoreMetal
#elseif os(Android)
internal import GPUCoreVulkan
#endif

/// The layer shader, compiled for the device.
///
/// Metal builds it from `MetalLayerShaders`, and Vulkan from the SPIR-V the `CompileShaders` plugin makes from
/// `Shaders/layer.vert` and `Shaders/layer.frag`.
struct GPULayerShaders {
    let library: GPUPlatformDevice.ShaderLibrary
    let vertexFunction: StaticString
    let fragmentFunction: StaticString
}

#if os(macOS)
extension GPULayerShaders {
    init?(device: MetalDevice) {
        guard let library = device.makeShaderLibrary(source: MetalLayerShaders.source) else {
            return nil
        }

        self.init(library: library, vertexFunction: "layerVertex", fragmentFunction: "layerFragment")
    }
}
#elseif os(Android)
extension GPULayerShaders {
    init?(device: VulkanDevice) {
        let library = VulkanShaderLibrary(
            device: device,
            vertex: VulkanLayerShaders.vertex,
            fragment: VulkanLayerShaders.fragment
        )

        guard let library else {
            return nil
        }

        self.init(library: library, vertexFunction: "main", fragmentFunction: "main")
    }
}
#endif
