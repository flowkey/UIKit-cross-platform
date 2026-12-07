#version 450
// The layer shader's vertex stage on Vulkan. Keep it equivalent to `MetalLayerShaders` (Metal).

layout(location = 0) in vec4 position;
layout(location = 1) in vec4 localAndTexture;
layout(location = 2) in vec4 color;
layout(location = 3) in vec4 shapeRect;
layout(location = 4) in vec4 shape;
layout(location = 5) in vec4 maskRect;
layout(location = 6) in vec4 holeRect;

// Quarter turns clockwise of the screen's swapchain images, 0 for textures.
// Android shows the images as drawn instead of turning every frame on the GPU. Metal targets are never turned.
layout(push_constant) uniform Target { uint quarterTurns; } target;

layout(location = 0) out vec2 local;
layout(location = 1) out vec2 textureCoordinate;
layout(location = 2) out vec4 fragmentColor;
layout(location = 3) flat out vec4 fragmentShapeRect;
layout(location = 4) flat out vec4 fragmentShape;
layout(location = 5) flat out vec4 fragmentMaskRect;
layout(location = 6) flat out vec4 fragmentHoleRect;

void main() {
    vec4 turned = position;
    if (target.quarterTurns == 1u) turned.xy = vec2(position.y, -position.x);
    else if (target.quarterTurns == 2u) turned.xy = -position.xy;
    else if (target.quarterTurns == 3u) turned.xy = vec2(-position.y, position.x);
    gl_Position = turned;
    local = localAndTexture.xy;
    textureCoordinate = localAndTexture.zw;
    fragmentColor = color;
    fragmentShapeRect = shapeRect;
    fragmentShape = shape;
    fragmentMaskRect = maskRect;
    fragmentHoleRect = holeRect;
}
