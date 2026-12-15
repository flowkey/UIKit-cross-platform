#version 450
// A decoded video frame as opaque RGB, from a texture for each plane.
// Luma and planar chroma are one-channel textures, sampled as alpha. Interleaved chroma is bound to both chroma slots
// and holds Cb in red and Cr in alpha.

layout(set = 0, binding = 0) uniform sampler2D luma;
layout(set = 0, binding = 1) uniform sampler2D cb;
layout(set = 0, binding = 2) uniform sampler2D cr;

// Follows the vertex shader's 16-byte crop. Takes (Y, Cb, Cr, 1) in the stream's range to RGB.
layout(push_constant) uniform Conversion {
    layout(offset = 16) mat4 ycbcrToRGB;
    layout(offset = 80) float chromaIsInterleaved;
} conversion;

layout(location = 0) in vec2 textureCoordinate;
layout(location = 0) out vec4 color;

void main() {
    vec4 cbSample = texture(cb, textureCoordinate);
    float cbValue = conversion.chromaIsInterleaved > 0.5 ? cbSample.r : cbSample.a;
    vec4 ycbcr = vec4(texture(luma, textureCoordinate).a, cbValue, texture(cr, textureCoordinate).a, 1.0);
    color = vec4((conversion.ycbcrToRGB * ycbcr).rgb, 1.0);
}
