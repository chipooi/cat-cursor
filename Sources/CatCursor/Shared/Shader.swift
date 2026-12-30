/// The cat is a signed-distance model ray-marched on the GPU, so markings live on the
/// body and stay put from every angle. Three steps:
///   trace → flat colour + depth, ink → contour lines + sticker edge, blend → downsample + effects.
/// There is one text for all systems. It is written in the words Metal and HLSL have in common;
/// `metal` and `hlsl` add what differs.
enum ShaderText {
    static let metal = metalStart + replace(body, [
        ("@scene", ""), ("@deco", ""),
        ("@trace", """
        kernel void trace(constant Scene& s [[buffer(0)]],
                          texture2d<half, access::write> colourOut [[texture(0)]],
                          texture2d<half, access::write> depthOut [[texture(1)]],
                          uint2 id [[thread_position_in_grid]])
        """),
        ("@ink", """
        kernel void ink(constant Scene& s [[buffer(0)]],
                        texture2d<half, access::read> colourIn [[texture(0)]],
                        texture2d<half, access::read> depthIn [[texture(1)]],
                        texture2d<half, access::write> inkOut [[texture(2)]],
                        uint2 id [[thread_position_in_grid]])
        """),
        ("@blend", """
        kernel void blend(constant Scene& s [[buffer(0)]], constant Deco& d [[buffer(1)]],
                          texture2d<float> cat [[texture(0)]], texture2d<float, access::read> slate [[texture(1)]],
                          texture2d<float, access::write> blendOut [[texture(2)]], uint2 id [[thread_position_in_grid]])
        """),
    ])

    /// Direct3D 11 has no references: the two structures are globals there, and nobody passes them on.
    static let hlsl = replace(hlslStart + body, [
        ("@scene", "cbuffer SceneBuffer : register(b0) { Scene s; }"), ("@deco", "cbuffer DecoBuffer : register(b1) { Deco d; }"),
        ("constant Scene& s, ", ""), ("constant Scene& s)", ")"), ("constant Deco& d, ", ""),
        ("(s, ", "("), ("(s)", "()"), ("aim(d, ", "aim("),
        ("constexpr float2", "static const float2"), ("constant float", "static const float"), ("constant uint", "static const uint"),
        ("static float ", "float "), ("static float2 ", "float2 "), ("static float3 ", "float3 "), ("static float4 ", "float4 "), ("static bool ", "bool "),
        ("@trace", "[numthreads(8, 8, 1)] void trace(uint3 id3 : SV_DispatchThreadID)"),
        ("@ink", "[numthreads(8, 8, 1)] void ink(uint3 id3 : SV_DispatchThreadID)"),
        ("@blend", "[numthreads(8, 8, 1)] void blend(uint3 id3 : SV_DispatchThreadID)"),
    ])

    private static func replace(_ text: String, _ pairs: [(String, String)]) -> String {
        var bytes = Array(text.utf8)
        for (from, to) in pairs {
            let a = Array(from.utf8), b = Array(to.utf8)
            var out: [UInt8] = [], i = 0
            out.reserveCapacity(bytes.count + 256)
            while i < bytes.count {
                if bytes[i] == a[0], i + a.count <= bytes.count, bytes[i..<i + a.count].elementsEqual(a) { out += b; i += a.count }
                else { out.append(bytes[i]); i += 1 }
            }
            bytes = out
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static let metalStart = #"""
#include <metal_stdlib>
using namespace metal;
#define OUT(type) thread type&
#define LOOP
#define get(texture, at) texture.read(at)
#define put(texture, at, value) texture.write(value, at)
constexpr sampler tap(coord::pixel, filter::linear, address::clamp_to_edge);
#define soft(texture, at) texture.sample(tap, at, level(0))

"""#

    private static let hlslStart = #"""
#define mix lerp
#define OUT(type) out type
#define LOOP [loop]
#define get(texture_, at_) texture_[at_]
#define put(texture_, at_, value_) texture_[at_] = value_
#define id id3.xy
Texture2D<float4> colourIn : register(t0);
Texture2D<float2> depthIn : register(t1);
Texture2D<float4> cat : register(t2);
Texture2D<float4> slate : register(t3);
RWTexture2D<unorm float4> colourOut : register(u0);
RWTexture2D<float2> depthOut : register(u1);
RWTexture2D<unorm float4> inkOut : register(u2);
RWTexture2D<unorm float4> blendOut : register(u3);
// `at` always lies on the corner between four trace pixels: their average is what a linear sampler gives
float4 soft(Texture2D<float4> t, float2 at) {
    uint w, h; t.GetDimensions(w, h);
    int2 b = clamp(int2(at), int2(0, 0), int2(w, h) - 1), a = max(b - 1, int2(0, 0));
    return (t[a] + t[int2(b.x, a.y)] + t[int2(a.x, b.y)] + t[b]) * 0.25;
}

"""#

    private static let body = #"""
struct Scene {
    float4 view;                     // px per unit, centre x, centre y (trace px), supersample
    float4 right, up, dir, origin;   // ray basis in cat space
    float4 light;
    float4 hip, spine, chest;        // xyz + radius
    float4 headPos, headX, headY, headZ;
    float4 ear[8];                   // centre and three axes, left then right
    float4 leg[12];                  // hip, knee, paw for FL FR BL BR
    float4 paw[4];                   // cos, sin of the paw tilt
    float4 tail[9];
    float4 face;                     // eyes, happy, dizzy, mouth
    float4 gaze;                     // pupil, look x, look y, which cat (see `Look`)
    float4 edge;                     // ink width, sticker width (units), contour depth, alpha
    float4 area;                     // x0 y0 x1 y1 of the traced box (trace px)
    float4 ball[10];                 // bounding balls: trunk, skull, ears, legs, tail halves
};
@scene
constant uint Trunk = 1u, Skull = 2u, EarL = 4u, EarR = 8u, Leg0 = 16u, Legs = 0xF0u, TailA = 256u, TailB = 512u, Tail = 768u;

static float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}
static float cone(float3 p, float4 a, float4 b) {
    float3 ba = b.xyz - a.xyz, pa = p - a.xyz;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    return length(pa - ba * h) - mix(a.w, b.w, h);
}
static float ellip(float3 p, float3 r) {
    float k0 = length(p / r), k1 = length(p / (r * r));
    return k0 * (k0 - 1.0) / max(k1, 1e-4);
}
static float2 rot(float2 v, float a) { float c = cos(a), s = sin(a); return float2(c * v.x - s * v.y, s * v.x + c * v.y); }

static bool isBlack(constant Scene& s) { return s.gaze.w == 1.0; }
static bool isCalico(constant Scene& s) { return s.gaze.w == 2.0; }

static float3 toHead(constant Scene& s, float3 p) {     // headPos.w is the size of the head
    float3 q = (p - s.headPos.xyz) / s.headPos.w;
    return float3(dot(q, s.headX.xyz), dot(q, s.headY.xyz), dot(q, s.headZ.xyz));
}
static float skull(constant Scene& s, float3 q) {
    float d = ellip(q, float3(14.9, 13.0, 13.2));
    d = smin(d, ellip(float3(abs(q.x) - 6.8, q.y + 4.2, q.z - 1.2), float3(8.6, 7.8, 9.4)), 3.4);     // chubby cheeks
    if (!isBlack(s)) d = smin(d, ellip(q - float3(0, -5.6, 10.6), float3(4.2, 3.0, 2.5)), 2.4);
    return d * s.headPos.w;
}
// folded ear: a soft flap hinged on the top corner of the skull, hanging outward and forward
static float3 toEar(constant Scene& s, float3 p, int i) {
    float3 q = p - s.ear[i * 4].xyz;
    return float3(dot(q, s.ear[i * 4 + 1].xyz), dot(q, s.ear[i * 4 + 2].xyz), dot(q, s.ear[i * 4 + 3].xyz));
}
// pointed ear: a rounded triangle standing on its base
static float wedge(float2 p, float2 q) {      // tip at the origin, base at q.y, half as wide as q.x
    p.x = abs(p.x);
    float2 a = p - q * clamp(dot(p, q) / dot(q, q), 0.0, 1.0), b = p - q * float2(clamp(p.x / q.x, 0.0, 1.0), 1.0);
    float2 d = min(float2(dot(a, a), p.y * q.x - p.x * q.y), float2(dot(b, b), q.y - p.y));
    return -sqrt(d.x) * sign(d.y);
}
constant float2 kEar = float2(5.6, 9.4);
static float ear(constant Scene& s, float3 p, int i) {
    float3 q = toEar(s, p, i);
    if (s.gaze.w == 0.0) return ellip(q, float3(6.4, 3.3, 4.6));
    float2 w = float2(wedge(float2(q.x, kEar.y - q.y), kEar), abs(q.z) - mix(3.0, 0.5, clamp(q.y / kEar.y, 0.0, 1.0)));
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - 1.2;
}
static float ears(constant Scene& s, float3 p, uint mask) {
    float d = 1e3;
    if (mask & EarL) d = ear(s, p, 0);
    if (mask & EarR) d = min(d, ear(s, p, 1));
    return d;
}
static float3 pawSpace(constant Scene& s, float3 p, int i) {
    float3 v = p - s.leg[i * 3 + 2].xyz; float2 r = s.paw[i].xy;
    return float3(v.x, v.y * r.x + v.z * r.y, v.z * r.x - v.y * r.y);
}
static float legs(constant Scene& s, float3 p, uint mask, OUT(int) which) {
    float best = 1e3; which = 0;
    LOOP for (int i = 0; i < 4; i++) {
        if (!(mask & (Leg0 << i))) continue;
        float4 a = s.leg[i * 3], b = s.leg[i * 3 + 1], c = s.leg[i * 3 + 2];
        float d = min(cone(p, a, b), cone(p, b, c));
        d = smin(d, ellip(pawSpace(s, p, i) - float3(0, 0, 0.9), float3(4.6, 3.3, 5.0)), 1.6);
        if (d < best) { best = d; which = i; }
    }
    return best;
}
static float tail(constant Scene& s, float3 p, uint mask, OUT(float) at) {
    float best = 1e3; at = 0;
    int from = mask & TailA ? 0 : 4, to = mask & TailB ? 8 : 4;
    LOOP for (int i = from; i < to; i++) {
        float3 a = s.tail[i].xyz, ba = s.tail[i + 1].xyz - a, pa = p - a;
        float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
        float d = length(pa - ba * h) - mix(s.tail[i].w, s.tail[i + 1].w, h);
        if (d < best) { best = d; at = (float(i) + h) / 8.0; }
    }
    return best;
}
static float trunk(constant Scene& s, float3 p) { return smin(cone(p, s.hip, s.spine), cone(p, s.spine, s.chest), 2.0); }

/// Distance to the parts named in `mask`; the caller guarantees the others are out of reach.
static float map(constant Scene& s, float3 p, uint mask) {
    int w; float at, d = 1e3;
    if (mask & Trunk) d = trunk(s, p);
    if (mask & Legs) d = smin(d, legs(s, p, mask, w), 3.0);
    if (mask & Tail) d = smin(d, tail(s, p, mask, at), 1.6);
    if (mask & (Skull | EarL | EarR)) {
        float h = mask & Skull ? skull(s, toHead(s, p)) : 1e3;
        if (mask & (EarL | EarR)) h = smin(h, ears(s, p, mask), s.gaze.w == 0.0 ? 0.7 : 1.6);
        d = min(d, h);
    }
    return d;
}

// ---- markings ------------------------------------------------------------------------------

static float brush(float2 p, float2 a, float2 b, float wa, float wb) {   // tapered stroke
    float2 ba = b - a, pa = p - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h) - mix(wa, wb, h);
}
static float ring(float2 p, float r, float w) { return abs(length(p) - r) - w; }
static float fill(float d, float aa) { return smoothstep(aa, -aa, d); }

constant float3 kSilver = float3(0.690, 0.688, 0.700);
constant float3 kPale   = float3(0.815, 0.812, 0.820);
constant float3 kWhite  = float3(0.975, 0.965, 0.950);
constant float3 kInk    = float3(0.118, 0.118, 0.130);
constant float3 kIris   = float3(0.400, 0.690, 0.630);
constant float3 kIrisLo = float3(0.520, 0.790, 0.720);
constant float3 kNose   = float3(0.700, 0.330, 0.255);
constant float3 kMouth  = float3(0.560, 0.180, 0.190);
constant float3 kTongue = float3(0.930, 0.560, 0.560);
constant float3 kNight  = float3(0.050, 0.050, 0.058);     // the black cat
constant float3 kFold   = float3(0.230, 0.230, 0.255);     // its limbs in front of each other
constant float3 kYellow = float3(1.000, 0.935, 0.270);
constant float3 kCream  = float3(0.985, 0.975, 0.955);     // the calico
constant float3 kGinger = float3(0.945, 0.600, 0.275);
constant float3 kCoal   = float3(0.205, 0.195, 0.205);
constant float3 kAmber  = float3(0.860, 0.640, 0.180);
constant float3 kAmberLo = float3(0.965, 0.800, 0.330);
constant float3 kRose   = float3(0.945, 0.690, 0.670);
constant float3 kBlush  = float3(0.965, 0.560, 0.540);

static float blob(float2 p, float2 c, float2 r) { p = (p - c) / r; return (length(p) - 1.0) * min(r.x, r.y); }

static float3 trunkColour(constant Scene& s, float3 p, float aa) {
    aa *= 1.25;                                                    // the markings are measured on a body a quarter larger
    float3 axis = s.chest.xyz - s.hip.xyz; float len = length(axis); axis /= len;
    float3 side = normalize(float3(1, 0, 0) - axis * axis.x), top = cross(axis, side);
    float3 r = p - s.hip.xyz;
    float z = dot(r, axis) / len;
    r -= (s.spine.xyz - (s.hip.xyz + s.chest.xyz) * 0.5) * max(0.0, 1.0 - abs(z * 2.0 - 1.0));    // markings follow the spine
    float x = dot(r, side), y = dot(r, top);
    float rad = mix(s.hip.w, s.chest.w, clamp(z, 0.0, 1.0));
    if (isCalico(s)) {
        // patches, different on either side; the belly stays white
        float2 g = float2((z - 0.5) * 17.0, atan2(x, y) * 12.0 * min(1.0, rad / 8.9));
        g += float2(0.9 * sin(g.y * 0.42 + 1.0) + 0.5 * sin(g.y * 0.9), 1.1 * sin(g.x * 0.50) + 0.5 * sin(g.x * 1.1 + 2.0));
        float ginger = min(min(blob(g, float2(-12.0, 9.0), float2(9.5, 14.0)), blob(g, float2(8.0, -13.0), float2(6.5, 11.0))), blob(g, float2(13.5, 14.0), float2(4.5, 7.0)));
        float coal = min(min(blob(g, float2(2.5, 11.0), float2(6.0, 11.5)), blob(g, float2(-9.5, -15.0), float2(8.5, 11.0))), blob(g, float2(-18.0, 20.0), float2(5.0, 6.0)));
        return mix(mix(kCream, kGinger, fill(ginger, aa)), kCoal, fill(coal, aa));
    }
    float a = atan2(abs(x), y) * 12.0 * min(1.0, rad / 8.9);      // 0 on the spine, ~37 on the belly
    float u = (z - 0.5) * 17.0;                                    // about -20 rump … +20 chest
    float2 f = float2(u, a);
    f += 0.45 * float2(sin(a * 0.55 + u * 0.3), sin(u * 0.6 + a * 0.2));

    float d = a < 8.0 ? abs(x) - 1.9 + 0.3 * sin(u * 0.7) : 1e3;     // spine
    // bull's-eye on the flank
    float2 c = (f - float2(-6.5, 19.0)) / float2(1.0, 1.12);
    d = min(d, length(c - float2(0.6, 1.0)) - 3.2);
    d = min(d, max(ring(c, 8.0, 1.75), c.y - 6.5 - c.x * 0.25));
    d = min(d, brush(f, float2(-17.0, 10.0), float2(-15.5, 24.0), 1.2, 0.5));
    // shoulder bars
    d = min(d, brush(f, float2(6.2, 5.0), float2(5.0, 25.0), 1.7, 0.7));
    d = min(d, brush(f, float2(11.5, 7.0), float2(12.0, 21.0), 0.9, 1.3));
    // necklaces
    float n1 = abs(u - 14.5 + (a - 20.0) * 0.12) - 1.1, n2 = abs(u - 19.0 + (a - 22.0) * 0.10) - 0.8;
    d = min(d, max(n1, 15.0 - a)); d = min(d, max(n2, 17.0 - a));

    float3 col = mix(kSilver, kPale, fill(max(25.5 - a, -13.0 - u), aa));
    d = max(d, a - 31.0);
    return mix(col, kInk, fill(d, aa));
}

static float3 legColour(constant Scene& s, float3 p, int i, float aa) {
    float3 a = s.leg[i * 3].xyz, c = s.leg[i * 3 + 2].xyz;
    float3 ax = c - a; float t = dot(p - a, ax) / dot(ax, ax);
    float len = length(ax), y = (1.0 - t) * len;                   // height above the paw centre
    if (isCalico(s)) {
        // the patches of the body run on into the thigh, the feet are white
        float sock = y - 6.0 - 0.6 * sin(p.z * 0.7 + float(i) * 2.0);
        float3 col = mix(kCream, trunkColour(s, p, aa), fill(-sock, aa));
        float3 k = pawSpace(s, p, i);
        return mix(col, kInk, 0.85 * fill(max(abs(abs(k.x) - 1.45) - 0.24, max(3.2 - k.z, abs(k.y + 0.4) - 1.6)), aa));
    }
    bool front = i < 2;
    float outer = (i % 2 == 0 ? 1.0 : -1.0) * (p.x - c.x);
    float wob = 0.35 * sin(p.z * 0.9) + outer * 0.10;
    float d = 1e3;
    if (front) d = min(d, abs(y - 5.6 + wob) - 1.0);
    else       d = min(d, abs(y - 5.4 + wob) - 0.85);
    float3 col = mix(kSilver, kInk, fill(d, aa));
    float3 k = pawSpace(s, p, i);
    float toe = max(k.y - 1.5 - 0.10 * k.z, length(k) - 7.0);
    col = mix(col, kWhite, fill(toe, aa));
    // toe creases
    float cr = max(abs(abs(k.x) - 1.45) - 0.24, max(3.2 - k.z, abs(k.y + 0.4) - 1.6));
    return mix(col, kInk, 0.85 * fill(cr, aa));
}

static float3 tailColour(constant Scene& s, float3 p, float t, float aa) {
    float v = t * 26.0;
    if (isCalico(s)) v += 1.1 * sin(p.x * 0.75 + 0.6);
    if (isCalico(s)) return mix(kGinger, kCoal, fill(min(abs(v - 7.5) - 3.0, 19.5 - v), aa));
    float d = min(min(abs(v - 4.5) - 1.35, abs(v - 10.0) - 1.45), abs(v - 15.6) - 1.55);
    d = min(d, 20.0 - v);
    return mix(kSilver, kInk, fill(d, aa));
}

/// Where the eyes sit: measured from the middle of an eye, in the units its parts are drawn in.
constant float2 kEye = float2(7.5, -1.9), kEyeSize = float2(1.20, 1.28);
static float2 toEye(float m, float y) { return (float2(m, y) - kEye) / kEyeSize; }
static float blush(float m, float y) { return smoothstep(1.0, 0.35, length((float2(m, y) - float2(12.4, -7.6)) / float2(3.1, 1.9))); }
static float smile(float2 n) {        // a small w
    n.x = abs(n.x);
    return min(brush(n, float2(0, -0.9), float2(0, -1.5), 0.25, 0.30), min(brush(n, float2(0, -1.5), float2(1.1, -2.2), 0.30, 0.32), brush(n, float2(1.1, -2.2), float2(2.3, -1.6), 0.32, 0.22)));
}

/// All there is to see of the black cat's face: two round yellow eyes, and a mouth when it opens.
static float3 nightFace(constant Scene& s, float3 q, float aa) {
    float3 col = kNight;
    if (q.z < 0.0) return col;
    float m = atan2(abs(q.x), q.z + 1.5) * 12.0, sx = q.x > 0 ? 1.0 : -1.0, open = s.face.x;
    float2 w = toEye(m, q.y);
    if (s.face.z > 0.5) {
        float2 r = rot(w, 0.785);
        return mix(col, kYellow, fill(min(brush(r, float2(-3.2, 0), float2(3.2, 0), 0.8, 0.8), brush(r, float2(0, -3.2), float2(0, 3.2), 0.8, 0.8)), aa));
    }
    if (open > 0.12) {
        float cut = mix(-3.6, 5.2, open);
        float2 g = rot(float2(w.x * sx, w.y) - float2(s.gaze.y, s.gaze.z) * 1.35, 0.12);
        float2 r = mix(float2(1.0, 2.6), float2(3.1, 3.4), s.gaze.x);
        cut += (0.9 - 0.12 * w.x - 0.10 * w.x * w.x) * smoothstep(1.0, 0.85, open);
        float eye = max(length(w) - 4.3, w.y - cut), pupil = (length(g / r) - 1.0) * r.x;
        float shine = min(length(float2(w.x * sx, w.y) - float2(s.gaze.y, s.gaze.z) * 1.35 - float2(-1.1, 1.3)) - 0.85, length(float2(w.x * sx, w.y) - float2(s.gaze.y, s.gaze.z) * 1.35 - float2(1.0, -1.2)) - 0.4);
        col = mix(col, kYellow, fill(max(eye, -pupil), aa));
        col = mix(col, float3(1, 1, 1), fill(max(shine, eye), aa));
    } else {
        float k = s.face.y > 0.5 ? -0.13 : 0.11;
        col = mix(col, kYellow, fill(max(abs(w.y + 1.0 - k * w.x * w.x + k * 5.0) - 0.55, abs(w.x) - 3.6), aa));
    }
    if (s.face.w > 0.08) {
        float2 o = float2(m, q.y + 6.6 + s.face.w * 1.2), r = float2(2.6, 0.6 + 2.9 * s.face.w);
        float mo = (length(o / r) - 1.0) * min(r.x, r.y);
        col = mix(col, kMouth, fill(mo, aa));
        col = mix(col, kTongue, fill(max(mo, length(o - float2(0, -1.6 * s.face.w)) - 1.7), aa));
    }
    return col;
}
static float3 calicoHead(float3 q, float aa) {
    // ginger on its left, coal on its right, a white blaze between them that widens over the muzzle
    float x = q.x + 0.5 * sin(q.y * 0.7) + 0.3 * sin(q.z * 0.8), low = q.y + 0.6 * sin(q.x * 0.6);
    float blaze = 0.6 + 0.10 * max(0.0, 9.0 - q.y);
    float ginger = max(blaze - x, max(-4.2 - low, -9.5 - q.z));
    float coal = max(blaze + 0.8 + x, max(1.4 - low - 0.25 * max(0.0, -q.z), -11.0 - q.z));
    return mix(mix(kCream, kGinger, fill(ginger, aa)), kCoal, fill(coal, aa));
}
static float3 earColour(constant Scene& s, float3 p, bool left, float aa) {
    if (isBlack(s)) return kNight;
    if (!isCalico(s)) return kSilver;
    float3 q = toEar(s, p, left ? 0 : 1);
    float inside = wedge(float2(q.x, kEar.y - q.y - 1.2), kEar * 0.78) + 0.4;
    return mix(left ? kGinger : kCoal, kRose, fill(max(inside, 0.9 - q.z), aa));
}

static float3 headColour(constant Scene& s, float3 q, float aa) {
    aa /= s.headPos.w;
    if (isBlack(s)) return nightFace(s, q, aa);
    bool calico = isCalico(s);
    float m = abs(q.x);
    float2 f = float2(m, q.y);
    float3 col = kSilver;
    bool front = q.z > 0.0;
    float d = 1e3;

    // forehead, running over the crown to the nape
    if (front) {
        float down = smoothstep(1.2, 9.0, q.y);
        if (q.y > 1.6) d = min(d, m - mix(0.15, 1.35, down));
        d = min(d, brush(f, float2(2.5, 3.6), float2(4.8, 12.4), 0.30, 1.0));
        d = min(d, brush(f, float2(5.6, 5.6), float2(6.6, 7.6), 0.25, 0.45));
    } else {
        d = min(d, m - mix(1.35, 1.9, smoothstep(0.0, -7.0, q.z)));
        d = min(d, max(abs(m - 4.8 - 0.05 * (12.4 - q.y)) - 1.0 + 0.08 * (12.4 - q.y), 2.0 - q.y));
    }
    // cheeks: strokes pointing at the eye, seen from front and side
    float2 g = float2(q.z, q.y);
    if (m > 8.5) {
        d = min(d, brush(g, float2(6.8, -0.6), float2(-3.0, -1.6), 0.25, 1.0));
        d = min(d, brush(g, float2(7.0, -4.2), float2(-2.0, -5.4), 0.25, 0.95));
        d = min(d, brush(g, float2(5.0, -7.6), float2(-2.0, -8.8), 0.25, 0.8));
        d = min(d, brush(g, float2(-6.6, 5.0), float2(-5.6, -10.0), 1.0, 0.7));
    }
    col = calico ? calicoHead(q, aa) : mix(col, kInk, fill(d, aa));
    if (!front) return col;

    // pale mask and muzzle, wrapped around the skull so the eyes still read from the side
    m = atan2(m, q.z + 1.5) * 12.0; f.x = m;
    if (!calico) col = mix(col, kPale, fill(length(toEye(m, q.y)) - 4.9, aa));
    float mz = min(length((f - float2(2.4, -7.2)) / float2(3.7, 3.0)) * 3.0 - 3.0,
                   length((f - float2(0.0, -6.4)) / float2(2.9, 3.2)) * 3.0 - 3.0);
    col = mix(col, kWhite, fill(mz, aa));
    col = mix(col, kBlush, (calico ? 0.55 : 0.42) * blush(m, q.y));

    // eyes
    float open = s.face.x, happy = s.face.y, dizzy = s.face.z;
    float lid = max(open, dizzy);
    if (dizzy > 0.5) {
        float2 w = rot(toEye(m, q.y), 0.785);
        float mark = min(brush(w, float2(-3.0, 0), float2(3.0, 0), 0.62, 0.62), brush(w, float2(0, -3.0), float2(0, 3.0), 0.62, 0.62));
        col = mix(col, kInk, fill(mark, aa));
    } else if (lid > 0.12) {
        float2 w = toEye(m, q.y);
        // eyelid edge: an arch falling away outwards, which reads as content rather than cross
        float cut = mix(-3.2, 4.6, lid) + (0.8 - 0.12 * w.x - 0.10 * w.x * w.x) * smoothstep(1.0, 0.85, lid);
        float rim = max(length(w) - 4.0, w.y - cut);
        rim = min(rim, max(abs(w.y - cut) - 0.5, length(w) - 4.3) + (lid > 0.97 ? 9.0 : 0.0));
        float ly = min(1.5, cut);
        rim = min(rim, brush(w, float2(3.0, ly), float2(4.9, ly + 1.0), 0.75, 0.2));   // lash flick
        col = mix(col, kInk, fill(rim, aa));
        float inner = max(length(w + float2(0, 0.1)) - 3.25, w.y - cut + 0.45);
        float3 iris = mix(calico ? kAmber : kIris, calico ? kAmberLo : kIrisLo, smoothstep(0.5, -2.5, w.y));
        float sx = q.x > 0 ? 1.0 : -1.0;
        float2 g2 = float2(w.x * sx, w.y) - float2(s.gaze.y * 0.9, s.gaze.z * 0.9);
        float pup = length(g2 / float2(mix(0.55, 0.95, s.gaze.x), 1.0)) - mix(1.0, 2.55, s.gaze.x);
        iris = mix(iris, float3(0.05, 0.06, 0.07), fill(pup, aa));
        iris = mix(iris, float3(1, 1, 1), fill(length(g2 - float2(-0.95, 1.15)) - 0.95, aa));
        iris = mix(iris, float3(1, 1, 1), 0.8 * fill(length(g2 - float2(0.95, -1.15)) - 0.45, aa));
        col = mix(col, iris, fill(inner, aa));
    } else {
        // closed: a soft downward curve, or an upward one when happy
        float2 w = toEye(m, q.y - 0.6);
        float k = happy > 0.5 ? -0.13 : 0.11;
        float cv = abs(w.y - k * w.x * w.x + k * 5.0) - 0.62;
        col = mix(col, kInk, fill(max(cv * 0.85, abs(w.x) - 3.5), aa));
    }

    // nose and mouth
    float2 n = float2(m, q.y + 4.9);
    float nose = length(max(float2(n.x - 0.75 - 0.45 * n.y, abs(n.y) - 0.35), 0.0)) - 0.55;
    float open2 = s.face.w;
    if (open2 > 0.08) {
        float2 o = float2(m, q.y + 6.6 + open2 * 1.2);
        float2 r = float2(2.6, 0.6 + 2.9 * open2);
        float mo = (length(o / r) - 1.0) * min(r.x, r.y);
        col = mix(col, kInk, fill(mo - 0.55, aa));
        col = mix(col, kMouth, fill(mo, aa));
        col = mix(col, kTongue, fill(max(mo, length(o - float2(0, -1.6 * open2)) - 1.7), aa));
    } else {
        col = mix(col, kInk, fill(smile(n), aa));
    }
    col = mix(col, kInk, fill(nose - 0.32, aa));
    col = mix(col, kNose, fill(nose, aa));
    return col;
}

// ---- passes --------------------------------------------------------------------------------

@trace {
    float2 px = float2(id) + s.area.xy + 0.5;
    float2 v = float2(px.x - s.view.y, s.view.z - px.y) / s.view.x;
    float3 o = s.origin.xyz + s.right.xyz * v.x + s.up.xyz * v.y;
    float3 dir = s.dir.xyz;

    // which parts can this ray touch, and between where and where
    uint mask = 0; float t = 1e3, tEnd = -1e3;
    LOOP for (uint i = 0; i < 10; i++) {
        float3 m = s.ball[i].xyz - o; float b = dot(m, dir), r2 = s.ball[i].w * s.ball[i].w - (dot(m, m) - b * b);
        if (r2 > 0) { float q = sqrt(r2); mask |= 1u << i; t = min(t, b - q); tEnd = max(tEnd, b + q); }
    }
    // ink only reads colour for hits. Misses need just the depth and outline distance.
    if (mask == 0) { put(depthOut, id, half4(1e3, 1e3, 0, 0)); return; }

    bool hit = false; float closest = 1e3, at0 = t, gap = 1;
    LOOP for (int i = 0; i < 150 && t < tEnd; i++) {
        float d = map(s, o + dir * t, mask);
        if (d < 0.03) { hit = true; break; }
        float next = max(d * 0.86, 0.07);
        if (d < closest) { closest = d; at0 = t; gap = next; }
        t += next;
    }
    if (!hit) {
        // rays are parallel, so the nearest approach is the distance to the outline on screen
        if (closest < s.edge.y + 1.2) { LOOP for (int i = 0; i < 3; i++) {
            float a = map(s, o + dir * (at0 - gap * 0.5), mask), b = map(s, o + dir * (at0 + gap * 0.5), mask);
            if (min(a, b) < closest) { closest = min(a, b); at0 += a < b ? -gap * 0.5 : gap * 0.5; }
            gap *= 0.5;
        } }
        put(depthOut, id, half4(1e3, half(closest), 0, 0)); return;
    }

    float3 p = o + dir * t;
    float2 e = float2(0.06, -0.06);
    float3 n = normalize(e.xyy * map(s, p + e.xyy, mask) + e.yyx * map(s, p + e.yyx, mask) +
                         e.yxy * map(s, p + e.yxy, mask) + e.xxx * map(s, p + e.xxx, mask));
    float aa = 0.75 / s.view.x / max(0.35, abs(dot(n, dir)));

    float3 q = toHead(s, p);
    int w; float at;
    float dT = trunk(s, p), dL = legs(s, p, mask, w), dA = mask & Tail ? tail(s, p, mask, at) : 1e3, dS = skull(s, q), dE = ears(s, p, mask);
    float3 col; float part;
    if (min(dS, dE) < min(min(dT, dL), dA)) {
        if (dE < dS - 0.15) { col = earColour(s, p, ear(s, p, 0) < ear(s, p, 1), aa); part = 2; }
        else { col = headColour(s, q, aa); part = 1; }
    } else if (dA < min(dT, dL)) { col = tailColour(s, p, at, aa); part = 3; }
    else if (dL < dT) { col = legColour(s, p, w, aa); part = 4 + w; }
    else { col = trunkColour(s, p, aa); part = 8; }

    if (isBlack(s) && part > 2.5) col = kNight;
    // one soft step of shade underneath
    float bright = smoothstep(-0.38, -0.22, dot(n, s.light.xyz));
    col *= mix(0.86, 1.0, bright);
    put(colourOut, id, half4(half3(col), 1));
    put(depthOut, id, half4(half(t), half(part), 0, 0));
}

@ink {
    constexpr float2 ringOf[16] = {
        float2(1, 0), float2(0.92388, 0.38268), float2(0.70711, 0.70711), float2(0.38268, 0.92388),
        float2(0, 1), float2(-0.38268, 0.92388), float2(-0.70711, 0.70711), float2(-0.92388, 0.38268),
        float2(-1, 0), float2(-0.92388, -0.38268), float2(-0.70711, -0.70711), float2(-0.38268, -0.92388),
        float2(0, -1), float2(0.38268, -0.92388), float2(0.70711, -0.70711), float2(0.92388, -0.38268) };
    int2 c = int2(id), hi = int2(s.area.zw - s.area.xy) - 1;
    half2 me = half2(get(depthIn, id).xy);
    if (me.x > 900) {                                   // outside: sticker edge or nothing
        put(inkOut, id, float(me.y) < s.edge.y ? half4(0.985, 0.982, 0.975, 1) : half4(0, 0, 0, 0));
        return;
    }
    float w = s.edge.x * s.view.x; bool drawn = false, rim = false;
    LOOP for (int i = 0; i < 16 && !drawn; i++) {
        float2 v = ringOf[i];
        if (get(depthIn, uint2(clamp(c + int2(round(v * w)), int2(0, 0), hi))).x > 900) { drawn = rim = true; break; }
        half2 o = half2(get(depthIn, uint2(clamp(c + int2(round(v * w * 0.72)), int2(0, 0), hi))).xy);
        drawn = (o.x - me.x > half(s.edge.z) && !(me.y == 1 && o.y == 1)) || (s.gaze.w == 0.0 && me.y == 2 && o.y == 1 && v.y > 0.35);     // overlap, or fold of the ear
    }
    float3 stroke = !isBlack(s) ? kInk : rim ? kNight : kFold;
    put(inkOut, id, drawn ? half4(half3(stroke), 1) : half4(get(colourIn, id)));
}

struct Deco {
    float4 view;       // px per unit, centre (px), 1 if the effects slate is in use
    float4 paper;
    float4 shadow;     // centre, cos, sin of the facing direction
    float4 shadowSize; // length, width, strength, ground foreshortening
    float4 spot;       // 0 none / 1 dot / 2 text beam, stretch x, stretch y, 1 if under the paw
    float4 dust[6];    // centre, radius, alpha
    float4 box;        // pixels anything is drawn in
    float4 effects;    // pixel bounds of the tile with the drawn effects
};
@deco
static float4 over(float4 top, float4 below) { return top + below * (1 - top.a); }
static float4 aim(constant Deco& d, float2 u, float px) {
    float4 paper = float4(0.985, 0.982, 0.975, 1), ink = float4(kInk, 1);
    if (d.spot.x > 1.5) {
        float2 a = abs(u);
        float k = min(length(a - float2(0, clamp(a.y, 0.0, 6.0))), brush(a, float2(0.2, 6.1), float2(2.1, 7.0), 0, 0));
        return over(ink * saturate(0.5 - (k - 0.7) / px), paper * saturate(0.5 - (k - 1.8) / px));
    }
    float r = length(u / d.spot.yz), f = px / min(d.spot.y, d.spot.z);
    float4 halo = float4(0, 0, 0, 0.17 * smoothstep(5.0 + 1.7 * px, 5.0 - 0.5 * px, r));
    return over(ink * saturate(0.5 - (r - 3.1) / f), over(paper * saturate(0.5 - (r - 5.0) / f), halo));
}
// A compute pass on purpose: the first render pass a process makes costs about 100 MB here.
@blend {
    float2 pos = float2(id) + 0.5;
    float4 c = d.paper;
    if (any(pos < d.box.xy) || any(pos > d.box.zw)) { put(blendOut, id, c); return; }
    float px = 1.0 / d.view.x;
    float2 u = float2(pos.x - d.view.y, d.view.z - pos.y) * px;             // units from the hot spot

    float2 g = u - d.shadow.xy; g.y /= d.shadowSize.w;
    g = float2(dot(g, float2(d.shadow.z, d.shadow.w)), dot(g, float2(-d.shadow.w, d.shadow.z))) / d.shadowSize.xy;
    float r = length(g);
    if (r < 1) { float a = (r < 0.55 ? mix(0.30, 0.24, r / 0.55) : 0.24 * (1 - r) / 0.45) * d.shadowSize.z; c = over(float4(float3(0.05, 0.05, 0.08) * a, a), c); }
    LOOP for (int i = 0; i < 6 && d.dust[i].w > 0; i++) {
        float k = length((u - d.dust[i].xy) / float2(1, 0.7)) - d.dust[i].z, a = d.dust[i].w * saturate(0.5 - k / px);
        c = over(float4(float3(0.55, 0.55, 0.58) * a, a), c);
    }
    bool aimed = d.spot.x > 0.5 && all(abs(u) < 11);
    float4 mark = float4(0, 0, 0, 0);
    if (aimed) mark = aim(d, u, px);
    if (d.spot.w > 0.5) c = over(mark, c);

    float2 at = pos * s.view.w - s.area.xy;                           // middle of a 2×2 block
    if (all(at > 0) && all(at < s.area.zw - s.area.xy)) c = over(soft(cat, at) * s.edge.w, c);

    if (d.spot.w < 0.5) c = over(mark, c);
    if (d.view.w > 0.5 && all(pos >= d.effects.xy) && all(pos < d.effects.zw))
        c = over(get(slate, id - uint2(d.effects.xy)), c);
    put(blendOut, id, c);
}
"""#
}
