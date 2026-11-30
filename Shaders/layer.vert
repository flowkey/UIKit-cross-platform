#version 450
// The layer shader's vertex stage on Vulkan. Keep it equivalent to `MetalLayerShaders` (Metal).

layout(location = 0) in vec4 position;
layout(location = 1) in vec4 localAndTexture;
layout(location = 2) in vec4 colour;
layout(location = 3) in vec4 shapeRect;
layout(location = 4) in vec4 shape;
layout(location = 5) in vec4 maskRect;

layout(location = 0) out vec2 local;
layout(location = 1) out vec2 textureCoordinate;
layout(location = 2) out vec4 fragmentColour;
layout(location = 3) flat out vec4 fragmentShapeRect;
layout(location = 4) flat out vec4 fragmentShape;
layout(location = 5) flat out vec4 fragmentMaskRect;

void main() {
    gl_Position = position;
    local = localAndTexture.xy;
    textureCoordinate = localAndTexture.zw;
    fragmentColour = colour;
    fragmentShapeRect = shapeRect;
    fragmentShape = shape;
    fragmentMaskRect = maskRect;
}
