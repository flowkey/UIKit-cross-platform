#version 450
// One triangle covering the target. A copy of video.vert, as shaders compile in vertex and fragment pairs.
// The texture coordinates span the decoded frame's crop rectangle.

layout(push_constant) uniform Crop {
    vec2 origin;
    vec2 size;
} crop;

layout(location = 0) out vec2 textureCoordinate;

void main() {
    vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
    textureCoordinate = crop.origin + corner * crop.size;
    gl_Position = vec4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
}
