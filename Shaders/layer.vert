#version 450
// The layer shader's vertex stage on Vulkan. Keep it equivalent to `MetalLayerShaders` (Metal).

layout(location = 0) in vec4 position;
layout(location = 1) in vec4 localAndTexture;
layout(location = 2) in vec4 colour;
layout(location = 3) in vec4 shapeRect;
layout(location = 4) in vec4 shape;
layout(location = 5) in vec4 maskRect;

// Quarter turns clockwise of the screen's swapchain images (0 for textures): Android shows them as drawn rather than turning
// every frame on the GPU. Metal targets are never turned.
layout(push_constant) uniform Target { uint quarterTurns; } target;

layout(location = 0) out vec2 local;
layout(location = 1) out vec2 textureCoordinate;
layout(location = 2) out vec4 fragmentColour;
layout(location = 3) flat out vec4 fragmentShapeRect;
layout(location = 4) flat out vec4 fragmentShape;
layout(location = 5) flat out vec4 fragmentMaskRect;

void main() {
    vec4 turned = position;
    if (target.quarterTurns == 1u) turned.xy = vec2(position.y, -position.x);
    else if (target.quarterTurns == 2u) turned.xy = -position.xy;
    else if (target.quarterTurns == 3u) turned.xy = vec2(-position.y, position.x);
    gl_Position = turned;
    local = localAndTexture.xy;
    textureCoordinate = localAndTexture.zw;
    fragmentColour = colour;
    fragmentShapeRect = shapeRect;
    fragmentShape = shape;
    fragmentMaskRect = maskRect;
}
