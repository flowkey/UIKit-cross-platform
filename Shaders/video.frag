#version 450
// A decoded video frame as opaque RGB.
// The immutable sampler converts from the decoder's YCbCr format.

layout(set = 0, binding = 0) uniform sampler2D frame;

layout(location = 0) in vec2 textureCoordinate;
layout(location = 0) out vec4 color;

void main() {
    color = vec4(texture(frame, textureCoordinate).rgb, 1.0);
}
