#include <metal_stdlib>
using namespace metal;

struct Corner {
    float4 position [[position]];
    float2 at;
};

vertex Corner pictureVertex(uint id [[vertex_id]]) {
    const float2 at = float2(id & 1, id >> 1);
    return {float4(at.x * 2 - 1, 1 - at.y * 2, 0, 1), at};
}

struct Look {
    float2 size;      // of the picture, in its pixels
    float scanlines;  // 0 to 1
};

// Sharp pixels that are all equally large: only the display pixels where two of the C64's meet mix them.
fragment float4 pictureFragment(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]], constant Look &look [[buffer(0)]]) {
    constexpr sampler mixing(filter::linear, address::clamp_to_edge);
    const float2 pixel = in.at * look.size, width = max(fwidth(pixel), 1e-5);
    const float2 edge = floor(pixel - 0.5) + 0.5;   // the center of the pixel before
    const float2 part = clamp((pixel - edge - 0.5) / width + 0.5, 0.0, 1.0);
    float3 color = picture.sample(mixing, (edge + part) / look.size).rgb;
    // Darker between the lines. Bright ones are wider, as on a tube. Not where the display is too coarse for it.
    const float between = 0.5 - 0.5 * cos(2 * M_PI_F * pixel.y);
    const float light = dot(color, float3(0.2126, 0.7152, 0.0722));
    const float fine = smoothstep(0.5, 0.34, width.y);
    color *= 1 - look.scanlines * fine * (1 - between) * (1 - 0.5 * light);
    return float4(color, 1);
}
