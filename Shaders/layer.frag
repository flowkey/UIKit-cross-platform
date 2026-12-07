#version 450
// The layer shader's fragment stage on Vulkan. Keep it equivalent to `MetalLayerShaders` (Metal).

layout(location = 0) in vec2 local;
layout(location = 1) in vec2 textureCoordinate;
layout(location = 2) in vec4 color;
layout(location = 3) flat in vec4 shapeRect;
layout(location = 4) flat in vec4 shape;
layout(location = 5) flat in vec4 maskRect;
layout(location = 6) flat in vec4 holeRect;

layout(set = 0, binding = 0) uniform sampler2D image;
layout(set = 0, binding = 1) uniform sampler2D mask;

layout(location = 0) out vec4 result;

// Quarter turns clockwise of the screen's swapchain images, 0 for textures.
// Android shows the images as drawn instead of turning every frame on the GPU. Metal targets are never turned.
layout(push_constant) uniform Target { uint quarterTurns; } target;

// Where the fragment lands on the unturned target, as a fraction of it.
// `pixel` is one pixel's size in that fraction.
vec2 targetCoordinate(vec2 pixel) {
    vec2 fragment = gl_FragCoord.xy;
    if (target.quarterTurns == 1u) return vec2(fragment.y * pixel.x, 1.0 - fragment.x * pixel.y);
    if (target.quarterTurns == 2u) return 1.0 - fragment * pixel;
    if (target.quarterTurns == 3u) return vec2(1.0 - fragment.y * pixel.x, fragment.x * pixel.y);
    return fragment * pixel;
}

// How much of a gaussian blurred edge covers a point `distance` outside it.
// The error function is Abramowitz and Stegun's 7.1.27, within 5e-4.
float blurredEdgeCoverage(float distance, float standardDeviation) {
    float x = abs(distance) / (standardDeviation * 1.41421356);
    float polynomial = 1.0 + x * (0.278393 + x * (0.230389 + x * (0.000972 + x * 0.078108)));
    float polynomialSquared = polynomial * polynomial;
    float errorFunction = 1.0 - 1.0 / (polynomialSquared * polynomialSquared);
    return 0.5 - 0.5 * sign(distance) * errorFunction;
}

// Signed distance to a rounded box of `halfSize` centered on the origin.
float roundedBoxDistance(vec2 point, vec2 halfSize, float radius) {
    vec2 outside = abs(point) - halfSize + radius;
    return min(max(outside.x, outside.y), 0.0) + length(max(outside, 0.0)) - radius;
}

// The rounded rectangle's signed distance at `local`.
// Only the corners in the CACornerMask bits are rounded.
float shapeDistance(vec4 rect, float cornerRadius, uint roundedCorners) {
    vec2 halfSize = rect.zw * 0.5;
    vec2 point = local - (rect.xy + halfSize);
    uint corner = (point.y < 0.0 ? 0u : 2u) + (point.x < 0.0 ? 0u : 1u);
    float largestRadius = min(cornerRadius, min(halfSize.x, halfSize.y));
    float radius = (roundedCorners & (1u << corner)) != 0u ? largestRadius : 0.0;
    return roundedBoxDistance(point, halfSize, radius);
}

void main() {
    uint mode = uint(shape.w);
    uint kind = mode & 3u;
    if (kind == 1u) {
        vec2 coordinate = (mode & 16u) != 0u ? targetCoordinate(textureCoordinate) : textureCoordinate;
        vec4 texel = texture(image, coordinate);
        if ((mode & 4u) == 0u) { texel.rgb *= texel.a; }
        result = texel * vec4(color.rgb, 1.0) * color.a;
        if ((mode & 32u) != 0u) {
            float distance = shapeDistance(shapeRect, shape.x, uint(shape.z));
            float halfPixel = max(fwidth(distance), 1e-5) * 0.5;
            result *= 1.0 - smoothstep(-halfPixel, halfPixel, distance);
        }
    } else {
        float coverage = 1.0;
        if (kind == 2u) {
            // Anti-aliased over one pixel centered on the edge.
            // The border is the band between the outer edge and `shape.y` inside it.
            float distance = shapeDistance(shapeRect, shape.x, uint(shape.z));
            float halfPixel = max(fwidth(distance), 1e-5) * 0.5;
            coverage = (1.0 - smoothstep(-halfPixel, halfPixel, distance))
                - (1.0 - smoothstep(-halfPixel, halfPixel, distance + shape.y));
        } else if (kind == 3u) {
            // Core Animation blurs a shadow with a gaussian whose standard deviation is about `shadowRadius`.
            float blur = max(shape.y, 1e-5);
            coverage = blurredEdgeCoverage(shapeDistance(shapeRect, shape.x, uint(shape.z)), blur);
            if (holeRect.z > 0.0) {
                // The blur of the shape minus the hole is the blur of the shape minus the blur of the hole.
                float holeDistance = shapeDistance(holeRect, textureCoordinate.x, 15u);
                coverage = max(coverage - blurredEdgeCoverage(holeDistance, blur), 0.0);
            }
        }
        float alpha = color.a * coverage;
        result = vec4(color.rgb * alpha, alpha);
    }
    if ((mode & 8u) != 0u) {
        result *= texture(mask, (local - maskRect.xy) / maskRect.zw).a;
    }
}
