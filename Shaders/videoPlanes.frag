#version 450
// A decoded video frame as opaque RGB, from its luma and its interleaved chroma.
// Luma is a one-channel texture, sampled as alpha. Chroma has Cb in red and Cr in alpha.

layout(set = 0, binding = 0) uniform sampler2D luma;
layout(set = 0, binding = 1) uniform sampler2D chroma;

// Follows the vertex shader's 16-byte crop. Takes (Y, Cb, Cr, 1) in the stream's range to RGB.
layout(push_constant) uniform Conversion {
    layout(offset = 16) mat4 ycbcrToRGB;
} conversion;

layout(location = 0) in vec2 textureCoordinate;
layout(location = 0) out vec4 color;

void main() {
    vec4 cbcr = texture(chroma, textureCoordinate);
    vec4 ycbcr = vec4(texture(luma, textureCoordinate).a, cbcr.r, cbcr.a, 1.0);
    color = vec4((conversion.ycbcrToRGB * ycbcr).rgb, 1.0);
}
