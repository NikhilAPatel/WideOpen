// Studio photographs of lathed lenses, path traced. Offline only; the app ships the PNGs.
#include <metal_stdlib>
using namespace metal;

struct Ring { float r0, r1, y0, y1; float round; float mat; float knurl; float depth; float ticks; float pad0, pad1, pad2; };
struct Scene {
    float4 coatA, coatB, coatC;      // rgb, unused
    float glassR, glassY, glassAp;   // sphere radius, edge height, half-aperture
    float hollow;                    // radius of a mirror lens's central disc, 0 = none
    float height, width, scale; uint count;
    uint2 size; uint frame; uint spp;
};

static uint hash(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16; return x; }
static float rnd(thread uint &s) { s = hash(s + 0x9e3779b9u); return float(s >> 8) / 16777216.0; }

static float ringD(float3 p, float rad, float ang, constant Ring &g) {
    float r = rad;
    if (g.knurl > 0) {
        float w = fract(ang / 6.2831853 * g.knurl);
        float k = smoothstep(0.08, 0.22, w) - smoothstep(0.62, 0.76, w);
        r += g.depth * (1 - k);
    }
    float2 c = float2(g.r0 + g.r1, g.y0 + g.y1) * 0.5, h = float2(g.r1 - g.r0, g.y1 - g.y0) * 0.5 - g.round;
    float2 q = abs(float2(r, p.y) - c) - h;
    return length(max(q, 0)) + min(max(q.x, q.y), 0.0f) - g.round;
}
static float2 mapS(float3 p, constant Scene &s, constant Ring *g) {
    float rad = length(p.xz), ang = atan2(p.z, p.x) + 3.14159265;
    float2 best = float2(1e9, -1);
    for (uint i = 0; i < s.count; i++) {
        float d = ringD(p, rad, ang, g[i]);
        if (d < best.x) best = float2(d, float(i));
    }
    float cy = s.glassY - sqrt(max(s.glassR * s.glassR - s.glassAp * s.glassAp, 0.0f));
    float dg = max(max(length(p - float3(0, cy, 0)) - s.glassR, rad - s.glassAp), s.glassY - 0.12f - p.y);
    if (dg < best.x) best = float2(dg, 100);
    return best;
}
static float3 normalS(float3 p, constant Scene &s, constant Ring *g) {
    float e = 0.0006;
    float2 k = float2(1, -1);
    return normalize(k.xyy * mapS(p + k.xyy * e, s, g).x + k.yyx * mapS(p + k.yyx * e, s, g).x +
                     k.yxy * mapS(p + k.yxy * e, s, g).x + k.xxx * mapS(p + k.xxx * e, s, g).x);
}
static bool march(float3 o, float3 d, float tmax, constant Scene &s, constant Ring *g, thread float &t, thread float &id) {
    // Bounding cylinder first: most shadow rays miss.
    for (int i = 0; i < 150; i++) {
        float2 m = mapS(o + d * t, s, g);
        if (m.x < 0.0004) { id = m.y; return true; }
        t += m.x * 0.86;
        if (t > tmax) return false;
    }
    return false;
}

static float box(float3 d, float3 c, float3 u, float hw, float hh, float soft) {
    // Soft rectangle of light facing the origin, centred on direction c.
    float k = dot(d, c); if (k <= 0) return 0;
    float3 v = cross(c, u); float2 q = float2(dot(d, u), dot(d, v)) / k;
    return smoothstep(hw, hw - soft, abs(q.x)) * smoothstep(hh, hh - soft, abs(q.y));
}
static float3 env(float3 d) {
    float3 l = mix(float3(0.16, 0.16, 0.17), float3(0.05, 0.053, 0.06), smoothstep(-0.5, 0.3, d.y));
    float3 up = float3(0, 1, 0);
    float3 a = normalize(float3(-0.80, 0.62, 0.50)), b = normalize(float3(0.95, 0.22, -0.10)), c = normalize(float3(0.15, 1.0, -0.30));
    l += float3(1.0, 0.97, 0.93) * 7.5 * box(d, a, normalize(cross(up, a)), 0.42, 0.62, 0.10);
    l += float3(0.86, 0.93, 1.0) * 9.0 * box(d, b, normalize(cross(up, b)), 0.12, 0.95, 0.05);
    l += float3(1.0) * 3.6 * box(d, c, normalize(cross(float3(0, 0, 1), c)), 0.50, 0.26, 0.10);
    return l;
}

static float3 ggx(float3 n, float a, float2 u) {
    float phi = 6.2831853 * u.x, ct = sqrt((1 - u.y) / (1 + (a * a - 1) * u.y)), st = sqrt(max(0.0f, 1 - ct * ct));
    float3 t = normalize(abs(n.y) < 0.9 ? cross(n, float3(0, 1, 0)) : cross(n, float3(1, 0, 0))), b = cross(n, t);
    return normalize(t * cos(phi) * st + b * sin(phi) * st + n * ct);
}
static float3 cosine(float3 n, float2 u) {
    float phi = 6.2831853 * u.x, r = sqrt(u.y);
    float3 t = normalize(abs(n.y) < 0.9 ? cross(n, float3(0, 1, 0)) : cross(n, float3(1, 0, 0))), b = cross(n, t);
    return normalize(t * cos(phi) * r + b * sin(phi) * r + n * sqrt(max(0.0f, 1 - u.y)));
}

struct Mat { float3 base; float3 f0; float rough; };
static Mat material(int m) {
    switch (m) {
        case 1: return { float3(0.020), float3(0.035), 0.62 };               // rubber
        case 2: return { float3(0), float3(0.86, 0.86, 0.85), 0.30 };        // steel mount
        case 3: return { float3(0), float3(0.90, 0.68, 0.33), 0.20 };        // brass
        case 4: return { float3(0.42, 0.015, 0.012), float3(0.05), 0.25 };   // red
        case 6: return { float3(0), float3(0.92), 0.10 };                    // chrome
        case 8: return { float3(0), float3(0.78, 0.78, 0.77), 0.42 };        // satin aluminium
        case 9: return { float3(0.045, 0.047, 0.050), float3(0.05), 0.38 };  // grey alloy
        case 10: return { float3(0.004), float3(0.02), 0.75 };               // baffle
        case 11: return { float3(0.62, 0.42, 0.05), float3(0.05), 0.30 };    // gold line
        case 12: return { float3(0.30, 0.31, 0.32), float3(0.05), 0.40 };    // light grey
        case 13: return { float3(0.02, 0.10, 0.45), float3(0.05), 0.28 };    // blue
        default: return { float3(0.022, 0.022, 0.024), float3(0.055), 0.30 }; // black anodised
    }
}

kernel void artTrace(texture2d<float, access::read_write> acc [[texture(0)]],
                     constant Scene &s [[buffer(0)]], constant Ring *g [[buffer(1)]],
                     uint2 p [[thread_position_in_grid]]) {
    if (p.x >= s.size.x || p.y >= s.size.y) return;
    uint seed = hash(p.x * 1973u + p.y * 9277u + s.frame * 26699u + 1u);
    float4 sum = 0;
    // Camera above and in front, long lens.
    float el = 0.60, az = 0.30;
    float3 fwd = -normalize(float3(sin(az) * cos(el), sin(el), cos(az) * cos(el)));
    float3 right = normalize(cross(fwd, float3(0, 1, 0))), up = cross(right, fwd);
    float3 target = float3(0, s.height * 0.5, 0);
    for (uint k = 0; k < s.spp; k++) {
        float2 j = float2(rnd(seed), rnd(seed));
        float2 uv = (float2(p) + j - 0.5 * float2(s.size)) / float(s.size.y) * s.scale;
        float3 o = target - fwd * 14 + right * uv.x - up * uv.y;
        float3 d = normalize(fwd + (right * uv.x - up * uv.y) * 0.035);
        float3 thr = 1, L = 0; float alpha = 0;
        for (int bounce = 0; bounce < 4; bounce++) {
            float t = bounce == 0 ? 8.0 : 0.004, id = -1;
            if (!march(o, d, bounce == 0 ? 22.0 : 7.0, s, g, t, id)) {
                if (bounce > 0) L += thr * env(d);
                break;
            }
            alpha = 1;
            float3 x = o + d * t, n = normalS(x, s, g);
            if (dot(n, d) > 0) n = -n;
            if (id > 99) {
                // Coated front group: several curved surfaces, each with its own coating colour.
                float3 c = 0;
                float cyF = s.glassY - sqrt(max(s.glassR * s.glassR - s.glassAp * s.glassAp, 0.0f));
                float f = pow(1 - saturate(-dot(d, n)), 5.0);
                c += env(reflect(d, n)) * (0.022 + 0.85 * f) * mix(float3(1), s.coatA.rgb * 2.2, 0.75 * (1 - f));
                for (int e = 0; e < 4; e++) {
                    float fe = float(e);
                    float R = s.glassR * (0.66 + 0.5 * fe), dy = s.glassAp * (0.10 + 0.24 * fe);
                    float3 cc = float3(0, cyF + s.glassR - dy + (e % 2 == 0 ? -R : R), 0);
                    float ap = s.glassAp * (0.90 - 0.13 * fe);
                    float3 oc = x - cc; float b = dot(oc, d), q = b * b - dot(oc, oc) + R * R;
                    if (q < 0) continue;
                    float tt = (e % 2 == 0 ? -b - sqrt(q) : -b + sqrt(q));
                    float3 y = x + d * max(tt, 0.0f);
                    float edge = smoothstep(ap, ap * 0.97, length(y.xz));
                    float3 nn = normalize(y - cc); if (dot(nn, d) > 0) nn = -nn;
                    float3 tint = e == 0 ? s.coatB.rgb : e == 1 ? s.coatC.rgb : e == 2 ? s.coatA.rgb : mix(s.coatB.rgb, s.coatC.rgb, 0.5);
                    c += env(reflect(d, nn)) * tint * edge * (0.085 - 0.014 * fe);
                    // Dark rings where one group's edge meets the next.
                    c += 0.006 * tint * smoothstep(0.03, 0.0, abs(length(y.xz) / ap - 0.985));
                }
                // Deep pupil with a faint coloured depth.
                float rr = length(x.xz) / s.glassAp;
                c += s.coatB.rgb * 0.010 * smoothstep(1.0, 0.2, rr);
                if (s.hollow > 0) {
                    float m = smoothstep(s.hollow, s.hollow * 0.97, length(x.xz));
                    c = mix(c, env(reflect(d, n)) * 0.04 + 0.004, m);
                }
                L += thr * c;
                break;
            }
            constant Ring &ring = g[int(id)];
            Mat m = material(int(ring.mat));
            if (ring.ticks > 0) {
                // Engraved scale: white marks, every fifth longer, one in orange.
                float ang = atan2(x.z, x.x) / 6.2831853 + 0.5, u = ang * ring.ticks, i = floor(u);
                float v = (x.y - ring.y0) / (ring.y1 - ring.y0);
                bool major = fmod(i, 5.0) < 0.5;
                float len = major ? 0.72 : 0.42, w = major ? 0.13 : 0.08;
                if (abs(fract(u) - 0.5) < w && v > 0.14 && v < 0.14 + len) {
                    bool orange = fmod(i, 15.0) < 0.5;
                    m = { orange ? float3(0.85, 0.33, 0.03) : float3(0.72), float3(0.04), 0.5 };
                }
            }
            float cosT = saturate(-dot(d, n));
            float3 F = m.f0 + (1 - m.f0) * pow(1 - cosT, 5.0) * (1 - m.rough * 0.7);
            float pS = clamp(max(F.x, max(F.y, F.z)), 0.12, 0.95);
            if (max(m.base.x, max(m.base.y, m.base.z)) < 0.001) pS = 1;
            if (rnd(seed) < pS) {
                float3 h = ggx(n, m.rough * m.rough, float2(rnd(seed), rnd(seed)));
                d = reflect(d, h);
                if (dot(d, n) <= 0) break;
                thr *= F / pS;
            } else {
                d = cosine(n, float2(rnd(seed), rnd(seed)));
                thr *= m.base * (1 - F) / (1 - pS);
            }
            o = x + n * 0.0025;
            if (max(thr.x, max(thr.y, thr.z)) < 0.003) break;
        }
        L = min(L, 8.0);
        sum += float4(L, alpha);
    }
    acc.write(acc.read(p) + sum, p);
}
