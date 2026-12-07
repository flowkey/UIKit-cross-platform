#if os(macOS)
/// The layer shader in MSL, compiled into `GPULayerShaders` when the screen is made.
///
/// Keep it equivalent to the Vulkan shaders `Shaders/layer.vert` and `Shaders/layer.frag`.
enum MetalLayerShaders {
    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexIn {
            float4 position [[attribute(0)]];
            float4 localAndTexture [[attribute(1)]];
            float4 color [[attribute(2)]];
            float4 shapeRect [[attribute(3)]];
            float4 shape [[attribute(4)]];
            float4 maskRect [[attribute(5)]];
            float4 holeRect [[attribute(6)]];
        };

        struct Varyings {
            float4 position [[position]];
            float2 local;
            float2 textureCoordinate;
            float4 color;
            float4 shapeRect [[flat]];
            float4 shape [[flat]];
            float4 maskRect [[flat]];
            float4 holeRect [[flat]];
        };

        vertex Varyings layerVertex(VertexIn in [[stage_in]]) {
            Varyings out;
            out.position = in.position;
            out.local = in.localAndTexture.xy;
            out.textureCoordinate = in.localAndTexture.zw;
            out.color = in.color;
            out.shapeRect = in.shapeRect;
            out.shape = in.shape;
            out.maskRect = in.maskRect;
            out.holeRect = in.holeRect;
            return out;
        }

        // How much of a gaussian blurred edge covers a point `distance` outside it.
        // The error function is Abramowitz and Stegun's 7.1.27, within 5e-4.
        static float blurredEdgeCoverage(float distance, float standardDeviation) {
            float x = abs(distance) / (standardDeviation * 1.41421356);
            float polynomial = 1.0 + x * (0.278393 + x * (0.230389 + x * (0.000972 + x * 0.078108)));
            float polynomialSquared = polynomial * polynomial;
            float errorFunction = 1.0 - 1.0 / (polynomialSquared * polynomialSquared);
            return 0.5 - 0.5 * sign(distance) * errorFunction;
        }

        // Signed distance to a rounded box of `halfSize` centered on the origin.
        static float roundedBoxDistance(float2 point, float2 halfSize, float radius) {
            float2 outside = abs(point) - halfSize + radius;
            return min(max(outside.x, outside.y), 0.0) + length(max(outside, 0.0)) - radius;
        }

        // The rounded rectangle's signed distance at `local`.
        // Only the corners in the CACornerMask bits are rounded.
        static float shapeDistance(float2 local, float4 shapeRect, float cornerRadius, uint roundedCorners) {
            float2 halfSize = shapeRect.zw * 0.5;
            float2 point = local - (shapeRect.xy + halfSize);
            uint corner = (point.y < 0.0 ? 0u : 2u) + (point.x < 0.0 ? 0u : 1u);
            float largestRadius = min(cornerRadius, min(halfSize.x, halfSize.y));
            float radius = (roundedCorners & (1u << corner)) != 0u ? largestRadius : 0.0;
            return roundedBoxDistance(point, halfSize, radius);
        }

        fragment float4 layerFragment(
            Varyings in [[stage_in]],
            texture2d<float> image [[texture(0)]],
            texture2d<float> mask [[texture(1)]],
            sampler imageSampler [[sampler(0)]],
            sampler maskSampler [[sampler(1)]]
        ) {
            uint mode = uint(in.shape.w);
            uint kind = mode & 3u;
            float4 result;
            if (kind == 1u) {
                float2 coordinate = (mode & 16u) != 0u ? in.position.xy * in.textureCoordinate : in.textureCoordinate;
                float4 texel = image.sample(imageSampler, coordinate);
                if ((mode & 4u) == 0u) { texel.rgb *= texel.a; }
                result = texel * float4(in.color.rgb, 1.0) * in.color.a;
                if ((mode & 32u) != 0u) {
                    float distance = shapeDistance(in.local, in.shapeRect, in.shape.x, uint(in.shape.z));
                    float halfPixel = max(fwidth(distance), 1e-5) * 0.5;
                    result *= 1.0 - smoothstep(-halfPixel, halfPixel, distance);
                }
            } else {
                float coverage = 1.0;
                if (kind == 2u) {
                    // Anti-aliased over one pixel centered on the edge.
                    // The border is the band between the outer edge and `shape.y` inside it.
                    float distance = shapeDistance(in.local, in.shapeRect, in.shape.x, uint(in.shape.z));
                    float halfPixel = max(fwidth(distance), 1e-5) * 0.5;
                    coverage = (1.0 - smoothstep(-halfPixel, halfPixel, distance))
                        - (1.0 - smoothstep(-halfPixel, halfPixel, distance + in.shape.y));
                } else if (kind == 3u) {
                    // Core Animation blurs a shadow with a gaussian whose standard deviation is about `shadowRadius`.
                    float distance = shapeDistance(in.local, in.shapeRect, in.shape.x, uint(in.shape.z));
                    float blur = max(in.shape.y, 1e-5);
                    coverage = blurredEdgeCoverage(distance, blur);
                    if (in.holeRect.z > 0.0) {
                        // The blur of the shape minus the hole is the blur of the shape minus the blur of the hole.
                        float holeDistance = shapeDistance(in.local, in.holeRect, in.textureCoordinate.x, 15u);
                        coverage = max(coverage - blurredEdgeCoverage(holeDistance, blur), 0.0);
                    }
                }
                float alpha = in.color.a * coverage;
                result = float4(in.color.rgb * alpha, alpha);
            }
            if ((mode & 8u) != 0u) {
                float2 maskCoordinate = (in.local - in.maskRect.xy) / in.maskRect.zw;
                result *= mask.sample(maskSampler, maskCoordinate).a;
            }
            return result;
        }
        """
}
#endif
