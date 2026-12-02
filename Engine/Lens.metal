#include <metal_stdlib>
using namespace metal;

// Layered, occlusion-aware lens blur built on a five-component circular-separable
// convolution. Depth is split into layers of signed blur radius q = sign(r)·log2(1+|r|).
// Inside a layer the radius still varies per pixel, so layers only decide what occludes what.

struct Uniforms {
    float2 size;        // working resolution, px
    float  diag;        // px
    float  maxRadius;   // px
    float  photoFocal, lensFocal, fNumber, focus;
    float  mapping, swirl, squeeze, dispersion;
    float  lateral, glow, falloff, beta;
};

struct LayerUniforms {
    float index;      // q of this layer
    float scale;      // 2^k downsample
    float first;      // 1 for the farthest layer
    float rHi;        // max radius, layer px
    float nearEdge, farEdge; // q range this layer owns
    float farSoft;           // half-width of the hand-over to the next farther layer
    float pad;
    float count;      // kernel-sum table length
    float sumStep;
    float support;
    float component;
    float2 size;      // layer size, px
    float4 comp[5];   // a, b, A, B
};

constant bool ANISO  [[function_constant(0)]];
constant bool CHROMA [[function_constant(1)]];

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge, coord::normalized);

static inline float max3v(float3 c) { return max(c.r, max(c.g, c.b)); }
static inline int mirrorIdx(int i, int n) {
    if (i < 0) i = -i - 1;
    if (i >= n) i = 2 * n - 1 - i;
    return clamp(i, 0, n - 1);
}

// MARK: Highlight recovery. Exactly inverted by `unboost`, so untouched pixels come back as they were.
constant float kKnee = 0.55;
static inline float3 boostColor(float3 c, float beta) {
    float m = max3v(c);
    if (m <= kKnee || beta <= 0) return c;
    float u = min((m - kKnee) / (1 - kKnee), 1.0f);
    float m2 = kKnee + (1 - kKnee) * u / (1 - beta * u);
    return c * (m2 / m);
}
static inline float3 unboostColor(float3 c, float beta) {
    float m = max3v(c);
    if (m <= kKnee || beta <= 0) return c;
    float u = (m - kKnee) / (1 - kKnee);
    float m1 = min(kKnee + (1 - kKnee) * u / (1 + beta * u), 1.0f);
    return c * (m1 / m);
}

kernel void boostPhoto(texture2d<float, access::read> src [[texture(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       constant Uniforms &u [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    float3 c = max(src.read(p).rgb, 0);
    dst.write(float4(boostColor(c, u.beta), 1), p);
}

// MARK: Depth → working resolution, guided by the photo.
kernel void guideLow(texture2d<float, access::sample> photo [[texture(0)]],
                     texture2d<float, access::write> dst [[texture(1)]],
                     uint2 p [[thread_position_in_grid]]) {
    float2 ds = float2(dst.get_width(), dst.get_height());
    float3 s = 0;
    for (int j = 0; j < 3; j++) for (int i = 0; i < 3; i++)
        s += photo.sample(linearClamp, (float2(p) + (float2(i, j) + 0.5) / 3) / ds).rgb;
    dst.write(float4(sqrt(max(s / 9, 0)), 1), p);
}

// Snaps the soft rim of a depth edge to whichever plateau it is closer to. Over five pixels
// only an occlusion edge changes inverse depth this much; real slopes pass through untouched.
kernel void sharpenDepth(texture2d<float, access::read> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         uint2 p [[thread_position_in_grid]]) {
    int2 hi2 = int2(src.get_width(), src.get_height()) - 1;
    float c = src.read(p).r, lo = c, hi = c;
    for (int j = -2; j <= 2; j++) for (int i = -2; i <= 2; i++) {
        float v = src.read(uint2(clamp(int2(p) + int2(i, j), int2(0), hi2))).r;
        lo = min(lo, v); hi = max(hi, v);
    }
    float snapped = c > 0.5 * (lo + hi) ? hi : lo;
    float rel = (hi - lo) / max(hi, 1e-6);
    // Also leave far, nearly infinite regions alone: tiny absolute steps there mean nothing.
    float k = smoothstep(0.18, 0.30, rel) * step(0.02, hi - lo);
    dst.write(float4(k >= 0.5 ? snapped : c), p);
}

kernel void refineDepth(texture2d<float, access::read> low [[texture(0)]],
                        texture2d<float, access::read> guide [[texture(1)]],
                        texture2d<float, access::read> photo [[texture(2)]],
                        texture2d<float, access::write> dst [[texture(3)]],
                        uint2 p [[thread_position_in_grid]]) {
    float2 ls = float2(low.get_width(), low.get_height());
    float2 ds = float2(dst.get_width(), dst.get_height());
    float2 c = (float2(p) + 0.5) / ds * ls - 0.5;
    int2 b = int2(round(c));
    float3 col = sqrt(max(photo.read(p).rgb, 0));
    float lo = 1e9, hi = -1e9;
    float v[81], w[81];
    int n = 0;
    for (int j = -4; j <= 4; j++) for (int i = -4; i <= 4; i++) {
        int2 q = clamp(b + int2(i, j), int2(0), int2(ls) - 1);
        float d = low.read(uint2(q)).r;
        float3 g = guide.read(uint2(q)).rgb - col;
        float2 o = float2(b + int2(i, j)) - c;
        v[n] = d;
        w[n] = exp(-dot(o, o) / 10.0 - dot(g, g) / (2 * 0.06 * 0.06)) + 1e-4 * exp(-dot(o, o));
        lo = min(lo, d); hi = max(hi, d); n++;
    }
    // Weighted median, by bisection. It can only return depths that exist: a blend across
    // an edge belongs to neither surface, and one that lands on the focal plane shows up as
    // a sharp speck on an out-of-focus outline.
    float sum = 0, W = 0;
    for (int k = 0; k < 81; k++) { sum += v[k] * w[k]; W += w[k]; }
    float a = lo, z = hi;
    for (int it = 0; it < 12; it++) {
        float m = 0.5 * (a + z), below = 0;
        for (int k = 0; k < 81; k++) below += v[k] <= m ? w[k] : 0;
        if (below >= 0.5 * W) z = m; else a = m;
    }
    float med = lo, best = 1e9, target = 0.5 * (a + z);
    for (int k = 0; k < 81; k++) { float d = abs(v[k] - target); if (d < best) { best = d; med = v[k]; } }
    float rel = (hi - lo) / max(hi, 1e-6);
    dst.write(float4(mix(sum / W, med, smoothstep(0.04, 0.12, rel))), p);
}

// 3×3 median: removes single-pixel disagreements left by the guided step.
kernel void medianDepth(texture2d<float, access::read> src [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]],
                        uint2 p [[thread_position_in_grid]]) {
    int2 hi = int2(src.get_width(), src.get_height()) - 1;
    float v[9]; int n = 0;
    for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++)
        v[n++] = src.read(uint2(clamp(int2(p) + int2(i, j), int2(0), hi))).r;
    for (int a = 0; a < 5; a++) {
        int m = a;
        for (int b = a + 1; b < 9; b++) if (v[b] < v[m]) m = b;
        float t = v[a]; v[a] = v[m]; v[m] = t;
    }
    dst.write(float4(v[4]), p);
}

// MARK: Circle of confusion. Keep in step with ThinLens.radius.
static inline float cocRadius(float iz, constant Uniforms &u) {
    float f = u.lensFocal, p = u.photoFocal, mm;
    if (u.mapping < 0.5) {
        float s = u.focus * f / p;
        float izp = iz / max(1 + iz * (s - u.focus), 0.05f);
        mm = f * f / (u.fNumber * max(s * 1000 - f, f)) * (1 - s * izp);
    } else {
        mm = f * p / (u.fNumber * max(u.focus * 1000 - f, f)) * (1 - u.focus * iz);
    }
    return clamp(0.5 * mm / 43.267 * u.diag, -u.maxRadius, u.maxRadius);
}

kernel void cocMap(texture2d<float, access::read> iz [[texture(0)]],
                   texture2d<float, access::write> dst [[texture(1)]],
                   constant Uniforms &u [[buffer(0)]],
                   uint2 p [[thread_position_in_grid]]) {
    float r = cocRadius(iz.read(p).r, u);
    dst.write(float4(sign(r) * log2(1 + abs(r))), p);
}

// q + a mask that drops pixels hugging a nearer object: they carry its colour.
kernel void edgeMask(texture2d<float, access::read> q [[texture(0)]],
                     texture2d<float, access::write> dst [[texture(1)]],
                     constant Uniforms &u [[buffer(0)]],
                     uint2 p [[thread_position_in_grid]]) {
    int2 hi = int2(u.size) - 1;
    float c = q.read(p).r, m = c;
    // Reach scales with the picture: about 5 px on a 2 MP preview.
    float reach = max(2.0f, u.diag / 400);
    for (int j = -3; j <= 3; j++) for (int i = -3; i <= 3; i++) {
        float2 o = float2(i, j) / 3;
        if (dot(o, o) > 1.15) continue;
        m = min(m, q.read(uint2(clamp(int2(p) + int2(round(o * reach)), int2(0), hi))).r);
    }
    dst.write(float4(c, 1 - smoothstep(0.7, 1.3, c - m), 0, 0), p);
}

kernel void qHistogram(texture2d<float, access::read> q [[texture(0)]],
                       device atomic_uint *bins [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    if (p.x * 2 >= q.get_width() || p.y * 2 >= q.get_height()) return;
    int b = clamp(int(round(q.read(p * 2).r)) + 10, 0, 20);
    atomic_fetch_add_explicit(&bins[b], 1, memory_order_relaxed);
}

// MARK: One layer: gather its pixels, then fill what is hidden behind nearer things.
kernel void layerPrep(texture2d<float, access::read> photo [[texture(0)]],
                      texture2d<float, access::read> qm [[texture(1)]],
                      texture2d<float, access::write> outA [[texture(2)]], // rgb·w, w
                      texture2d<float, access::write> outB [[texture(3)]], // r·w, S·v, v, w
                      constant Uniforms &u [[buffer(0)]],
                      constant LayerUniforms &l [[buffer(1)]],
                      uint2 p [[thread_position_in_grid]]) {
    int k = int(l.scale);
    int2 hi = int2(u.size) - 1;
    float4 a = 0, b = 0;
    for (int j = 0; j < k; j++) for (int i = 0; i < k; i++) {
        uint2 s = uint2(clamp(int2(p) * k + int2(i, j), int2(0), hi));
        float2 t = qm.read(s).rg;
        float q = t.r, m = max(t.g, 0.002f);
        float out = max(l.nearEdge - q, q - l.farEdge);
        float w = (1 - smoothstep(0.35, 0.6, out)) * m;
        float v = l.first > 0.5 ? 1 : smoothstep(l.nearEdge - 0.6, l.nearEdge - 0.35, q); // coverage is known wherever we see past this layer
        float S = l.first > 0.5 ? 1 : 1 - smoothstep(l.farEdge - l.farSoft, l.farEdge + l.farSoft, q);
        a += float4(photo.read(s).rgb, 1) * float4(float3(w), w);
        b += float4((exp2(abs(q)) - 1) / l.scale * w, S * v, v, w);
    }
    float n = 1.0 / float(k * k);
    outA.write(a * n, p); outB.write(b * n, p);
}

kernel void pushDown(texture2d<float, access::read> a [[texture(0)]],
                     texture2d<float, access::read> b [[texture(1)]],
                     texture2d<float, access::write> oa [[texture(2)]],
                     texture2d<float, access::write> ob [[texture(3)]],
                     uint2 p [[thread_position_in_grid]]) {
    int2 hi = int2(a.get_width(), a.get_height()) - 1;
    float4 sa = 0, sb = 0;
    for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
        uint2 q = uint2(min(int2(p) * 2 + int2(i, j), hi));
        sa += a.read(q); sb += b.read(q);
    }
    float w = min(sa.w, 1.0f), v = min(sb.z, 1.0f);
    float iw = sa.w > 1e-6 ? w / sa.w : 0, iv = sb.z > 1e-6 ? v / sb.z : 0;
    oa.write(sa * iw, p);
    ob.write(float4(sb.x * iw, sb.y * iv, sb.z * iv, sb.w * iw), p);
}

kernel void pullUp(texture2d<float, access::read> a [[texture(0)]],
                   texture2d<float, access::read> b [[texture(1)]],
                   texture2d<float, access::sample> ca [[texture(2)]],
                   texture2d<float, access::sample> cb [[texture(3)]],
                   texture2d<float, access::write> oa [[texture(4)]],
                   texture2d<float, access::write> ob [[texture(5)]],
                   constant float &top [[buffer(0)]],
                   uint2 p [[thread_position_in_grid]]) {
    float4 fa = a.read(p), fb = b.read(p);
    float3 rgb; float r, s;
    if (top > 0.5) {
        rgb = fa.w > 1e-6 ? fa.rgb / fa.w : float3(0);
        r = fb.w > 1e-6 ? fb.x / fb.w : 0;
        s = fb.z > 1e-6 ? fb.y / fb.z : 0;
    } else {
        float2 uv = (float2(p) + 0.5) / float2(a.get_width(), a.get_height());
        float4 c = ca.sample(linearClamp, uv), d = cb.sample(linearClamp, uv);
        float w = min(fa.w, 1.0f), v = min(fb.z, 1.0f);
        // Invented light never outshines paper white: no phantom bokeh behind subjects.
        rgb = fa.rgb + (1 - w) * min(c.rgb, 1.2f);
        r = fb.x + (1 - min(fb.w, 1.0f)) * d.x;
        s = fb.y + (1 - v) * d.y;
    }
    oa.write(float4(rgb, 1), p);
    ob.write(float4(r, s, 1, 1), p);
}

kernel void layerFinish(texture2d<float, access::read> a [[texture(0)]],
                        texture2d<float, access::read> b [[texture(1)]],
                        texture2d<float, access::write> src [[texture(2)]], // S·rgb, S
                        texture2d<float, access::write> rad [[texture(3)]],
                        constant LayerUniforms &l [[buffer(1)]],
                        uint2 p [[thread_position_in_grid]]) {
    int2 hi = int2(a.get_width(), a.get_height()) - 1;
    float s = 0, r = 0;
    for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++) {
        float k = float((2 - abs(i)) * (2 - abs(j))) / 16;
        float4 t = b.read(uint2(clamp(int2(p) + int2(i, j), int2(0), hi)));
        s += t.y * k; r += t.x * k;
    }
    if (l.first > 0.5) s = 1;
    s = saturate(s);
    src.write(float4(a.read(p).rgb * s, s), p);
    rad.write(float4(clamp(r, 0.0f, l.rHi)), p);
}

// MARK: Five-component circular-separable convolution
//
// exp((-b+ia)·xᵀQx) separates for any symmetric Q, not only for circles:
//   xᵀQx = q11 (x + (q12/q11) y)² + (q22 - q12²/q11) y²
// so the first pass runs along x and the second along a sheared y. That gives tangential
// "swirl" ellipses and anamorphic ovals at the cost of a plain disc.
struct Shape { float q11, qy, slope, rx, ry; };

static inline Shape shapeAt(float r, float2 uvPx, constant Uniforms &u) {
    Shape s;
    r = max(r, 1e-3f);
    if (!ANISO) { s.q11 = s.qy = 1 / (r * r); s.slope = 0; s.rx = s.ry = r; return s; }
    float2 d = (uvPx - 0.5 * u.size) / (0.5 * u.diag);
    float rho2 = dot(d, d);
    float2 e = rho2 > 1e-8 ? d / sqrt(rho2) : float2(1, 0);
    float k = abs(u.swirl) * rho2;
    float shrink = 1 - 0.62 * min(k, 1.0f), grow = 1 + 0.12 * min(k, 1.0f);
    float sr = u.swirl >= 0 ? shrink : grow, st = u.swirl >= 0 ? grow : shrink;
    // T = A · (sr·eeᵀ + st·(I - eeᵀ)), A = anamorphic scale
    float2x2 ee = float2x2(float2(e.x * e.x, e.x * e.y), float2(e.x * e.y, e.y * e.y));
    float2x2 T = float2x2(float2(st, 0), float2(0, st));
    T[0] += (sr - st) * ee[0]; T[1] += (sr - st) * ee[1];
    float2 A = float2(1 - 0.48 * u.squeeze, 1 + 0.06 * u.squeeze);
    T[0] *= A; T[1] *= A;
    float2x2 C = T * transpose(T);
    float det = C[0][0] * C[1][1] - C[0][1] * C[0][1];
    float i = 1 / (det * r * r);
    float q11 = C[1][1] * i, q12 = -C[0][1] * i, q22 = C[0][0] * i;
    s.q11 = q11; s.qy = q22 - q12 * q12 / q11; s.slope = -q12 / q11;
    s.rx = 1 / sqrt(q11); s.ry = 1 / sqrt(s.qy);
    return s;
}

// Radius multiplier per channel: longitudinal colour. Green rims behind, magenta in front.
static inline float4 channelScale(constant Uniforms &u, constant LayerUniforms &l) {
    if (!CHROMA) return 1;
    float e = 0.07 * u.dispersion * sign(l.index);
    return float4(1 - e, 1 + e, 1 - e, 1);
}

// Fades components out just inside the support so kernel sums vary smoothly with radius.
static inline float4 window(float4 x2) { return 1 - smoothstep(1.25, 1.44, x2); }

static inline float2 kSum(device const float2 *sums, constant LayerUniforms &l, int j, float r) {
    float x = clamp(r / l.sumStep, 0.0f, l.count - 1.001f);
    int i = int(x), o = j * int(l.count);
    return mix(sums[o + i], sums[o + i + 1], x - float(i));
}

static inline void kSum4(device const float2 *sums, constant LayerUniforms &l, int j, float r,
                         float4 sc, thread float4 &re, thread float4 &im) {
    if (CHROMA) {
        for (int c = 0; c < 4; c++) { float2 k = kSum(sums, l, j, r * sc[c]); re[c] = k.x; im[c] = k.y; }
    } else { float2 k = kSum(sums, l, j, r); re = k.x; im = k.y; }
}

kernel void cscH(texture2d<float, access::read> src [[texture(0)]],
                 texture2d<float, access::read> rad [[texture(1)]],
                 texture2d<float, access::write> outRe [[texture(2)]],
                 texture2d<float, access::write> outIm [[texture(3)]],
                 constant Uniforms &u [[buffer(0)]],
                 constant LayerUniforms &l [[buffer(1)]],
                 device const float2 *sums [[buffer(2)]],
                 constant int &j [[buffer(3)]],
                 uint2 p [[thread_position_in_grid]]) {
    int w = src.get_width();
    float r = rad.read(p).r;
    Shape s = shapeAt(r, (float2(p) + 0.5) * l.scale, u);
    float4 sc = channelScale(u, l), isc2 = 1 / (sc * sc);
    float reach = l.support * s.rx * (CHROMA ? max(sc.x, sc.y) : 1.0f);
    int n = int(reach);
    float a = l.comp[j].x, b = l.comp[j].y;
    float4 re = src.read(p), im = 0;
    for (int i = 1; i <= n; i++) {
        float4 x2 = float(i * i) * s.q11 * isc2;
        float4 e = exp(-b * x2) * window(x2);
        float4 c = e * cos(a * x2), t = e * sin(a * x2);
        float4 v = src.read(uint2(mirrorIdx(int(p.x) + i, w), p.y)) + src.read(uint2(mirrorIdx(int(p.x) - i, w), p.y));
        re += v * c; im += v * t;
    }
    float4 kr, ki;
    kSum4(sums, l, j, s.rx, sc, kr, ki);
    float4 m = 1 / (kr * kr + ki * ki);
    outRe.write((re * kr + im * ki) * m, p);
    outIm.write((im * kr - re * ki) * m, p);
}

kernel void cscV(texture2d<float, access::sample> inRe [[texture(0)]],
                 texture2d<float, access::sample> inIm [[texture(1)]],
                 texture2d<float, access::read> rad [[texture(2)]],
                 texture2d<float, access::read> prev [[texture(3)]],
                 texture2d<float, access::write> dst [[texture(4)]],
                 constant Uniforms &u [[buffer(0)]],
                 constant LayerUniforms &l [[buffer(1)]],
                 device const float2 *sums [[buffer(2)]],
                 constant int &j [[buffer(3)]],
                 uint2 p [[thread_position_in_grid]]) {
    int2 dim = int2(inRe.get_width(), inRe.get_height());
    float r = rad.read(p).r;
    Shape s = shapeAt(r, (float2(p) + 0.5) * l.scale, u);
    float4 sc = channelScale(u, l), isc2 = 1 / (sc * sc);
    int n = int(l.support * s.ry * (CHROMA ? max(sc.x, sc.y) : 1.0f));
    float a = l.comp[j].x, b = l.comp[j].y;
    float4 xr = inRe.read(p), xi = inIm.read(p);
    for (int i = 1; i <= n; i++) {
        float4 x2 = float(i * i) * s.qy * isc2;
        float4 e = exp(-b * x2) * window(x2);
        float4 c = e * cos(a * x2), t = e * sin(a * x2), vr, vi;
        if (ANISO) {
            float2 q0 = (float2(p) + 0.5 + float2(s.slope * i, i)) / float2(dim);
            float2 q1 = (float2(p) + 0.5 - float2(s.slope * i, i)) / float2(dim);
            vr = inRe.sample(linearClamp, q0) + inRe.sample(linearClamp, q1);
            vi = inIm.sample(linearClamp, q0) + inIm.sample(linearClamp, q1);
        } else {
            uint2 q0 = uint2(p.x, mirrorIdx(int(p.y) + i, dim.y)), q1 = uint2(p.x, mirrorIdx(int(p.y) - i, dim.y));
            vr = inRe.read(q0) + inRe.read(q1);
            vi = inIm.read(q0) + inIm.read(q1);
        }
        xr += vr * c - vi * t;
        xi += vr * t + vi * c;
    }
    float4 kr, ki;
    kSum4(sums, l, j, s.rx, sc, kr, ki);
    float A = l.comp[j].z, B = l.comp[j].w;
    float4 P = A * kr + B * ki, Q = A * ki - B * kr;
    dst.write(prev.read(p) + P * xr - Q * xi, p);
}

// Divides by the discrete kernel sum, so a flat field stays flat at any radius.
kernel void cscResolve(texture2d<float, access::read> acc [[texture(0)]],
                       texture2d<float, access::read> rad [[texture(1)]],
                       texture2d<float, access::write> dst [[texture(2)]],
                       constant Uniforms &u [[buffer(0)]],
                       constant LayerUniforms &l [[buffer(1)]],
                       device const float2 *sums [[buffer(2)]],
                       uint2 p [[thread_position_in_grid]]) {
    Shape s = shapeAt(rad.read(p).r, (float2(p) + 0.5) * l.scale, u);
    float4 sc = channelScale(u, l), N = 0;
    for (int j = 0; j < 5; j++) {
        float4 ar, ai, br, bi;
        kSum4(sums, l, j, s.rx, sc, ar, ai);
        kSum4(sums, l, j, s.ry, sc, br, bi);
        N += l.comp[j].z * (ar * br - ai * bi) + l.comp[j].w * (ar * bi + ai * br);
    }
    dst.write(max(acc.read(p) / max(N, 1e-3f), 0), p);
}

kernel void clearTexture(texture2d<float, access::write> dst [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    dst.write(float4(0), p);
}

kernel void composite(texture2d<float, access::read> back [[texture(0)]],
                      texture2d<float, access::sample> layer [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      constant Uniforms &u [[buffer(0)]],
                      constant LayerUniforms &l [[buffer(1)]],
                      uint2 p [[thread_position_in_grid]]) {
    float4 c;
    if (l.scale < 1.5) c = layer.read(p);
    else c = layer.sample(linearClamp, (float2(p) + 0.5) / (l.scale * l.size));
    float a = saturate(c.a);
    float3 b = l.first > 0.5 ? float3(0) : back.read(p).rgb;
    dst.write(float4(c.rgb + b * (1 - a), 1), p);
}

// MARK: Finish
kernel void glowDown(texture2d<float, access::sample> src [[texture(0)]],
                     texture2d<float, access::write> dst [[texture(1)]],
                     uint2 p [[thread_position_in_grid]]) {
    float2 ds = float2(dst.get_width(), dst.get_height()), uv = (float2(p) + 0.5) / ds, o = 0.5 / ds;
    float4 c = 4 * src.sample(linearClamp, uv);
    c += src.sample(linearClamp, uv + float2(o.x, o.y)) + src.sample(linearClamp, uv + float2(-o.x, o.y));
    c += src.sample(linearClamp, uv + float2(o.x, -o.y)) + src.sample(linearClamp, uv + float2(-o.x, -o.y));
    dst.write(c / 8, p);
}
kernel void glowUp(texture2d<float, access::sample> coarse [[texture(0)]],
                   texture2d<float, access::read> fine [[texture(1)]],
                   texture2d<float, access::write> dst [[texture(2)]],
                   uint2 p [[thread_position_in_grid]]) {
    float2 ds = float2(dst.get_width(), dst.get_height()), uv = (float2(p) + 0.5) / ds, o = 1.0 / ds;
    float4 c = 4 * coarse.sample(linearClamp, uv);
    c += 2 * (coarse.sample(linearClamp, uv + float2(o.x, 0)) + coarse.sample(linearClamp, uv - float2(o.x, 0)));
    c += 2 * (coarse.sample(linearClamp, uv + float2(0, o.y)) + coarse.sample(linearClamp, uv - float2(0, o.y)));
    c += coarse.sample(linearClamp, uv + o) + coarse.sample(linearClamp, uv - o);
    c += coarse.sample(linearClamp, uv + float2(o.x, -o.y)) + coarse.sample(linearClamp, uv + float2(-o.x, o.y));
    dst.write(mix(fine.read(p), c / 16, 0.6), p);
}

kernel void finishImage(texture2d<float, access::sample> img [[texture(0)]],
                        texture2d<float, access::sample> glow [[texture(1)]],
                        texture2d<float, access::write> dst [[texture(2)]],
                        constant Uniforms &u [[buffer(0)]],
                        uint2 p [[thread_position_in_grid]]) {
    float2 uv = (float2(p) + 0.5) / u.size, c = uv - 0.5;
    float2 d = c * u.size / (0.5 * u.diag);
    float rho2 = dot(d, d);
    float3 col;
    if (abs(u.lateral) > 1e-4) {
        float k = 0.0022 * u.lateral * rho2;
        col.r = img.sample(linearClamp, 0.5 + c * (1 + k)).r;
        col.g = img.read(p).g;
        col.b = img.sample(linearClamp, 0.5 + c * (1 - k)).b;
    } else col = img.read(p).rgb;
    col = mix(col, glow.sample(linearClamp, uv).rgb, 0.22 * u.glow);
    float cs = 1 / (1 + 0.55 * u.falloff * rho2);
    col *= cs * cs;
    dst.write(float4(unboostColor(max(col, 0), u.beta), 1), p);
}

// MARK: Display
struct QuadOut { float4 pos [[position]]; float2 uv; };
vertex QuadOut quadVertex(uint i [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
    float2 c = float2(i & 1, i >> 1);
    QuadOut o;
    float2 xy = mix(rect.xy, rect.zw, c); // clip space, y up
    o.pos = float4(xy, 0, 1);
    o.uv = float2(c.x, 1 - c.y);
    return o;
}
fragment float4 quadFragment(QuadOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    return float4(tex.sample(s, in.uv).rgb, 1);
}

// Depth preview: warm near, cool far, with the focal plane marked.
fragment float4 depthFragment(QuadOut in [[stage_in]], texture2d<float> qm [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float q = qm.sample(s, in.uv).r;
    float3 near = float3(0.93, 0.62, 0.28), far = float3(0.12, 0.24, 0.42);
    float t = saturate(abs(q) / 7);
    float3 c = mix(float3(0.86), q < 0 ? near : far, sqrt(t));
    c *= mix(1.0, 0.35, t * (q > 0 ? 1 : 0.4));
    return float4(c * c, 1);
}
