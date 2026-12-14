#include <metal_stdlib>
using namespace metal;

// The reply glow's layers, ported from Libraries.dev's Border Beam (the web
// `border-beam` 1.3.0, its rotate-family `md` beam, dark theme, as once
// vendored from BorderBeamKit commit dafcfc00): a stack of CSS-style
// radial-gradient colour blobs, a white highlight on top, cut to a 1 pt
// border band (stroke, bloom) or the whole rounded rect faded in from the
// edge (inner glow, with an inset white shadow).
//
// Where Border Beam masks its layers with one rotating conic window, the
// reply glow uses `PlaybackBeam`'s undulating swell, sampled from `swells`
// by arc length round the border, so the whole border always shows and
// some stretches burn brighter than others (user, 2026-12-14).

static float roundedRectSDF(float2 p, float2 halfSize, float radius) {
    float2 q = abs(p) - halfSize + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

static float4 srcOver(float4 src, float4 dst) {
    return src + dst * (1.0 - src.a);
}

// How far round the rounded border (0 to 1, clockwise from the top-left
// corner's end of the top edge, as `PlaybackBeam.borderPosition`) the
// nearest point of it to `p` is, by length along the straight edges.
static float borderPosition(float2 p, float2 size) {
    float perimeter = 2.0 * (size.x + size.y);
    float top = p.y, right = size.x - p.x, bottom = size.y - p.y, left = p.x;
    float m = min(min(top, right), min(bottom, left));
    if (m == top) return p.x / perimeter;
    if (m == right) return (size.x + p.y) / perimeter;
    if (m == bottom) return (size.x + size.y + (size.x - p.x)) / perimeter;
    return (2.0 * size.x + size.y + (size.y - p.y)) / perimeter;
}

// `swells` round the border, linearly interpolated and closed into a loop.
static float sampleSwell(device const float *swells, int count, float position) {
    float u = fract(position) * float(count) - 0.5;
    float base = floor(u);
    int i0 = (int(base) % count + count) % count;
    int i1 = (i0 + 1) % count;
    return mix(swells[i0], swells[i1], u - base);
}

// layerKind: 0 = stroke ring, 1 = inner glow, 2 = bloom ring (blurred by SwiftUI).
// blobs: 8 floats each — [radiusX, radiusY, centerXfrac, centerYfrac, r, g, b, a].
[[ stitchable ]] half4 replyGlowLayer(
    float2 position,
    half4 inColor,
    float2 size,
    float cornerRadius,
    float borderWidth,
    float layerKind,
    float edgeFade,          // inner layer: how far in from the edge it fades out
    device const float *blobs, int blobCount,
    device const float *swells, int swellCount,
    float windowFloor,       // the window's opacity where the swell ebbs
    float highlightPeak,     // the white highlight's alpha at the swell's height
    float opacity,
    float shadowAlpha,       // inner layer: the inset white shadow
    float shadowBlur
) {
    float2 center = size * 0.5;
    float2 rel = position - center;
    int kind = int(layerKind);

    float outerSDF = roundedRectSDF(rel, center, cornerRadius);
    float outerCov = 1.0 - smoothstep(-1.0, 0.0, outerSDF);
    float geom = outerCov;
    if (kind != 1) {
        float innerSDF = roundedRectSDF(rel, center - borderWidth, max(cornerRadius - borderWidth, 0.0));
        geom = outerCov - (1.0 - smoothstep(-1.0, 0.0, innerSDF));
    }
    if (geom <= 0.0) return half4(0.0);

    float swell = swellCount > 0 ? sampleSwell(swells, swellCount, borderPosition(position, size)) : 1.0;
    float mask = windowFloor + (1.0 - windowFloor) * swell;
    if (kind == 1) {
        float inside = -outerSDF;
        mask *= clamp(1.0 - inside / edgeFade, 0.0, 1.0);
    }
    if (mask <= 0.001) return half4(0.0);

    // The colour blobs, first on top.
    float4 acc = float4(0.0);
    int count = blobCount / 8;
    for (int i = count - 1; i >= 0; i--) {
        device const float *e = blobs + i * 8;
        float2 radii = float2(max(e[0], 0.001), max(e[1], 0.001));
        float2 c = float2(e[2], e[3]) * size;
        float d = length((position - c) / radii);
        float alpha = e[7] * clamp(1.0 - d, 0.0, 1.0);
        if (alpha <= 0.0) continue;
        acc = srcOver(float4(float3(e[4], e[5], e[6]) * alpha, alpha), acc);
    }

    // The white highlight (stroke) or bloom ring, brightest where the swell is high.
    if (highlightPeak > 0.0) {
        float a = highlightPeak * swell * swell;
        acc = srcOver(float4(float3(a), a), acc);
    }

    // Inner layer: the inset white shadow, strongest at the border.
    if (kind == 1 && shadowAlpha > 0.0 && shadowBlur > 0.0) {
        float fall = clamp(1.0 - (-outerSDF) / (shadowBlur + 1.0), 0.0, 1.0);
        float a = shadowAlpha * fall * fall;
        acc = srcOver(float4(float3(a), a), acc);
    }

    float finalA = acc.a * geom * mask * clamp(opacity, 0.0, 1.0);
    if (acc.a > 0.0001) {
        return half4(half3(acc.rgb / acc.a) * finalA, finalA);
    }
    return half4(0.0);
}
