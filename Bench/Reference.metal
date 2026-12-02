// Ground truth: a thin lens traced by brute force through a synthetic scene.
// No depth map, no layers, no separability. Used only to score the engine.
#include <metal_stdlib>
using namespace metal;

struct RefUniforms {
    float2 size; float focalPx; float apertureR; // metres
    float focus; float edge; float hollow; float pad; uint samples; uint grid;
};
struct Hit { float3 c; float z; };

static float hash21(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), f.x), mix(hash21(i + float2(0, 1)), hash21(i + 1), f.x), f.y);
}
// Camera at origin, +z forward, y down. Nearest hit of the ray o + d·z.
static Hit trace(float2 o, float2 d) {
    // 1. near twig at 0.9 m
    { float z = 0.9; float2 p = o + d * z;
      float2 q = float2(p.x * 0.94 + p.y * 0.34, -p.x * 0.34 + p.y * 0.94);
      float wob = 0.012 * sin(q.x * 14);
      bool leaf = length((p - float2(0.23, 0.17)) / float2(0.075, 0.05)) < 1;
      if ((abs(q.y - 0.13 - wob) < 0.011 && p.x > -0.08) || leaf) {
        float t = 0.5 + 0.5 * noise(p * 130);
        return { (leaf ? float3(0.16, 0.34, 0.07) : float3(0.22, 0.13, 0.07)) * t, z };
      } }
    // 2. subject at 2 m: a disc with fine print
    { float z = 2.0; float2 p = o + d * z - float2(-0.12, 0.02);
      if (length(p) < 0.30) {
        float s = step(0.5, fract(p.y * 42)) * step(0.35, noise(floor(p * float2(110, 42)) * 1.7));
        float3 c = mix(float3(0.62, 0.50, 0.36), float3(0.05, 0.06, 0.10), s * step(length(p), 0.25));
        return { c * (0.8 + 0.2 * noise(p * 60)), z };
      } }
    // 3. ground, 0.55 m below the lens
    float zg = (d.y > 1e-4) ? (0.55 - o.y) / d.y : 1e9;
    // 4. back wall at 9 m with lamps
    float zw = 9.0;
    if (zg > 0 && zg < zw) {
        float2 p = float2(o.x + d.x * zg, zg);
        float ck = fmod(floor(p.x * 3) + floor(p.y * 3) + 100, 2.0f);
        float3 c = mix(float3(0.10, 0.11, 0.13), float3(0.34, 0.32, 0.30), ck) * (0.7 + 0.3 * noise(p * 18));
        return { c, zg };
    }
    float2 p = o + d * zw;
    float3 c = mix(float3(0.06, 0.09, 0.14), float3(0.16, 0.13, 0.11), noise(p * 1.3)) * (0.75 + 0.25 * noise(p * 9));
    float2 g = float2(0.9, 0.7), id = floor(p / g), f = fract(p / g) - 0.5;
    float r = hash21(id);
    if (r > 0.35 && length(f * g - 0.2 * (float2(hash21(id + 7), hash21(id + 3)) - 0.5)) < 0.035) {
        float3 tint = mix(float3(1.0, 0.72, 0.38), float3(0.6, 0.8, 1.0), step(0.75, r));
        c = tint * 9.0;
    }
    return { c, zw };
}

kernel void refTrace(texture2d<float, access::write> color [[texture(0)]],
                     texture2d<float, access::write> invz [[texture(1)]],
                     constant RefUniforms &u [[buffer(0)]],
                     uint2 p [[thread_position_in_grid]]) {
    float2 c = float2(p) - 0.5 * u.size;
    float3 acc = 0; float W = 0;
    // Stratified over aperture and pixel together.
    for (uint k = 0; k < u.samples; k++) {
        float g = float(k) + hash21(float2(p) * 0.731 + 1.7);
        float2 jit = fract(float2(g * 0.7548776662, g * 0.5698402910));
        float2 d = (c + jit) / u.focalPx;
        float2 ap = 0; float w = 1;
        if (u.apertureR > 0) {
            float rr = sqrt((float(k) + 0.5) / float(u.samples));
            float th = 2.399963 * float(k) + 6.2831853 * hash21(float2(p) + 0.5);
            ap = u.apertureR * rr * float2(cos(th), sin(th));
        }
        float2 focusP = d * u.focus;
        float2 dir = (focusP - ap) / u.focus;
        Hit h = trace(ap, dir);
        acc += h.c * w; W += w;
        }
    color.write(float4(acc / W, 1), p);
    Hit h0 = trace(float2(0), (c + 0.5) / u.focalPx);
    invz.write(float4(1 / h0.z), p);
}

// Baseline: what a one-pass phone-style blur does. Gaussian, gathers by the centre pixel's radius.
kernel void naiveBlur(texture2d<float, access::read> src [[texture(0)]],
                      texture2d<float, access::read> rad [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      uint2 p [[thread_position_in_grid]]) {
    float r = exp2(abs(rad.read(p).r)) - 1;
    int2 hi = int2(src.get_width(), src.get_height()) - 1;
    float s = max(r * 0.5, 0.01f); float3 a = 0; float w = 0;
    int n = int(ceil(r * 1.2));
    int st = max(1, n / 24);
    for (int j = -n; j <= n; j += st) for (int i = -n; i <= n; i += st) {
        float g = exp(-float(i * i + j * j) / (2 * s * s));
        a += src.read(uint2(clamp(int2(p) + int2(i, j), int2(0), hi))).rgb * g; w += g;
    }
    dst.write(float4(a / w, 1), p);
}
