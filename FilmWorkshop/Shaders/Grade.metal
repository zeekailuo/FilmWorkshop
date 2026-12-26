// Derived from SpektraLab 1.3.4 (fd891c6), Canvas/Shaders.metal.
// GPL-3.0-or-later. The scan-side tone, balance, curves and vignette
// arithmetic is preserved. The iOS compute wrapper omits dormant masks and
// Digital Intermediate decoding; input/output remain encoded sRGB.

#include <metal_stdlib>
using namespace metal;

struct GradeUniforms {
    float3 wbGain; float exposureGain;
    float3 cbMaster; float contrast;
    float3 cbShadows; float brightness;
    float3 cbMidtones; float saturation;
    float3 cbHighlights; float highlights;
    float4 cbLum;
    float shadows; float blackPoint; float whitePoint;
    float vignetteAmount; float vignetteMidpoint;
    float midGrey;
    uint curvesActive; uint enabled;
};

static inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

static inline float tonePosition(float l, float midGrey) {
    float m = saturate(midGrey);
    if (m <= 0.0 || m >= 1.0) m = 0.5;
    return (l <= m) ? 0.5 * l / m : 0.5 + 0.5 * (l - m) / (1.0 - m);
}

static inline float curveLookup(texture2d<float> table, sampler s, float x, int row) {
    // CPU knots include both endpoints i/(N-1). Address their texel centres;
    // raw normalized x subtly changes identity channels when another is active.
    float n = float(table.get_width());
    return table.sample(s, float2((clamp(x, 0.0, 1.0) * (n - 1.0) + 0.5) / n, (float(row) + 0.5) / 5.0)).r;
}

static inline float3 layer2Tone(float3 c, constant GradeUniforms &u) {
    c *= u.wbGain;
    if (u.exposureGain != 1.0) {
        c = pow(max(c, 0.0), 2.2) * u.exposureGain;
        c = pow(c, 1.0 / 2.2);
    }
    if (u.contrast != 0.0) {
        float k = 1.0 + u.contrast * 1.2;
        c = (c - u.midGrey) * k + u.midGrey;
    }
    if (u.brightness != 0.0) {
        c = pow(max(c, 0.0), 1.0 / (1.0 + u.brightness * 0.8));
    }
    float l = tonePosition(luma(c), u.midGrey);
    if (u.shadows != 0.0) {
        float w = (1.0 - l); w = w * w;
        c += u.shadows * 0.25 * w * (1.0 - c);
    }
    if (u.highlights != 0.0) {
        float w = l * l;
        c += u.highlights * 0.25 * w * (u.highlights > 0 ? (1.0 - c) : c);
    }
    c = (c - u.blackPoint) / max(1.0 - u.blackPoint - u.whitePoint, 0.05);
    l = luma(c);
    c = l + (c - l) * u.saturation;
    {
        float ls = saturate(tonePosition(l, u.midGrey));
        float wS = (1.0 - ls) * (1.0 - ls);
        float wH = ls * ls;
        float wM = max(1.0 - wS - wH, 0.0);
        c += u.cbMaster + u.cbShadows * wS + u.cbMidtones * wM + u.cbHighlights * wH;
        c *= 1.0 + u.cbLum.x + u.cbLum.y * wS + u.cbLum.z * wM + u.cbLum.w * wH;
    }
    return c;
}

kernel void workshopGrade(texture2d<float, access::read> src [[texture(0)]],
                          texture2d<float, access::write> dst [[texture(1)]],
                          texture2d<float> curves [[texture(2)]],
                          constant GradeUniforms &u [[buffer(0)]],
                          constant uint4 &frame [[buffer(1)]],
                          constant uint2 &readOrigin [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float3 c = src.read(gid + readOrigin).rgb;
    if (u.enabled == 0) { dst.write(float4(c, 1), gid); return; }
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(gid + frame.xy) + 0.5) / float2(frame.zw);
    c = layer2Tone(c, u);
    if (u.curvesActive != 0) {
        c = saturate(c);
        float ly = luma(c);
        float ly2 = curveLookup(curves, lin, ly, 1);
        c *= (ly > 1e-4) ? (ly2 / ly) : 1.0;
        c = saturate(c);
        c = float3(curveLookup(curves, lin, c.r, 0), curveLookup(curves, lin, c.g, 0), curveLookup(curves, lin, c.b, 0));
        c = float3(curveLookup(curves, lin, c.r, 2), curveLookup(curves, lin, c.g, 3), curveLookup(curves, lin, c.b, 4));
    }
    if (u.vignetteAmount != 0.0) {
        float2 p = uv - 0.5;
        float d = length(p * 2.0);
        float fall = smoothstep(u.vignetteMidpoint * 1.2, 1.5, d);
        c *= 1.0 + u.vignetteAmount * fall * 0.9;
    }
    dst.write(float4(saturate(c), 1), gid);
}
