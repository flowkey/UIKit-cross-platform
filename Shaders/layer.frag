#version 450
// The layer shader's fragment stage on Vulkan. Keep it equivalent to `MetalLayerShaders` (Metal).

layout(location = 0) in vec2 local;
layout(location = 1) in vec2 textureCoordinate;
layout(location = 2) in vec4 colour;
layout(location = 3) flat in vec4 shapeRect;
layout(location = 4) flat in vec4 shape;
layout(location = 5) flat in vec4 maskRect;

layout(set = 0, binding = 0) uniform sampler2D image;
layout(set = 0, binding = 1) uniform sampler2D mask;

layout(location = 0) out vec4 result;

// Signed distance to a rounded box of `halfSize` centred on the origin.
float roundedBoxDistance(vec2 point, vec2 halfSize, float radius) {
    vec2 outside = abs(point) - halfSize + radius;
    return min(max(outside.x, outside.y), 0.0) + length(max(outside, 0.0)) - radius;
}

// The rounded rectangle's signed distance at `local`; only the corners in the CACornerMask bits are rounded.
float shapeDistance() {
    vec2 halfSize = shapeRect.zw * 0.5;
    vec2 point = local - (shapeRect.xy + halfSize);
    uint corner = (point.y < 0.0 ? 0u : 2u) + (point.x < 0.0 ? 0u : 1u);
    float radius = (uint(shape.z) & (1u << corner)) != 0u ? min(shape.x, min(halfSize.x, halfSize.y)) : 0.0;
    return roundedBoxDistance(point, halfSize, radius);
}

void main() {
    uint mode = uint(shape.w);
    uint kind = mode & 3u;
    if (kind == 1u) {
        vec2 coordinate = (mode & 16u) != 0u ? gl_FragCoord.xy * textureCoordinate : textureCoordinate;
        vec4 texel = texture(image, coordinate);
        if ((mode & 4u) == 0u) { texel.rgb *= texel.a; }
        result = texel * vec4(colour.rgb, 1.0) * colour.a;
        if ((mode & 32u) != 0u) {
            float distance = shapeDistance();
            float halfPixel = max(fwidth(distance), 1e-5) * 0.5;
            result *= 1.0 - smoothstep(-halfPixel, halfPixel, distance);
        }
    } else {
        float coverage = 1.0;
        if (kind == 2u) {
            // Anti-aliased over one pixel centred on the edge; the border is the band between the outer edge and `shape.y`
            // inside it.
            float distance = shapeDistance();
            float halfPixel = max(fwidth(distance), 1e-5) * 0.5;
            coverage = (1.0 - smoothstep(-halfPixel, halfPixel, distance))
                - (1.0 - smoothstep(-halfPixel, halfPixel, distance + shape.y));
        } else if (kind == 3u) {
            // A soft falloff centred on the edge: 50% on it, gone `shape.y` outside, full `shape.y` inside.
            float blur = max(shape.y, 1e-5);
            coverage = 1.0 - smoothstep(-blur, blur, shapeDistance());
        }
        float alpha = colour.a * coverage;
        result = vec4(colour.rgb * alpha, alpha);
    }
    if ((mode & 8u) != 0u) {
        result *= texture(mask, (local - maskRect.xy) / maskRect.zw).a;
    }
}
