#version 450
// A decoded video frame as opaque RGB, from a texture for each plane.
// Luma and planar chroma are one-channel textures, sampled as alpha. Interleaved chroma is one two-channel texture,
// bound to both chroma slots, holding the first of each pair in red and the second in alpha.

layout(set = 0, binding = 0) uniform sampler2D luma;
layout(set = 0, binding = 1) uniform sampler2D cb;
layout(set = 0, binding = 2) uniform sampler2D cr;

// Follows the vertex shader's 16-byte crop. Takes (Y, Cb, Cr, 1) in the stream's range to RGB.
// chromaOrder: 0 for Cb and Cr planes, 1 for Cb, Cr pairs, 2 for Cr, Cb pairs.
layout(push_constant) uniform Conversion {
    layout(offset = 16) mat4 ycbcrToRGB;
    layout(offset = 80) float chromaOrder;
} conversion;

layout(location = 0) in vec2 textureCoordinate;
layout(location = 0) out vec4 color;

void main() {
    vec4 chroma = texture(cb, textureCoordinate);
    vec2 cbcr = conversion.chromaOrder < 0.5 ? vec2(chroma.a, texture(cr, textureCoordinate).a)
        : conversion.chromaOrder < 1.5 ? chroma.ra
        : chroma.ar;
    vec4 ycbcr = vec4(texture(luma, textureCoordinate).a, cbcr, 1.0);
    color = vec4((conversion.ycbcrToRGB * ycbcr).rgb, 1.0);
}
