#include <metal_stdlib>
using namespace metal;

// One textured quad per page. Positions are drawable pixels, top-left origin.
struct PageUniforms {
    float4 rect;        // x, y, width, height of the page
    float4 clip;        // loupe circle: centre x, y, radius; radius 0 = no clip
    float3 black;       // per-channel levels ("clean up old paper")
    float opacity;
    float3 white;
    float dim;          // 0…1, darkens outside the spotlight
    float4 spotlight;   // region kept bright, in 0…1 page coordinates
    float2 viewport;    // drawable size in pixels
    float cutout;       // 1 = a cut-out figure: its own transparency counts
    float fast;         // 1 while moving quickly: cheap sampling
};

struct PageVertex {
    float4 position [[position]];
    float2 uv;
};

vertex PageVertex pageVertex(uint id [[vertex_id]], constant PageUniforms &u [[buffer(0)]]) {
    float2 corner = float2(id & 1, id >> 1);
    float2 p = u.rect.xy + corner * u.rect.zw;
    PageVertex out;
    out.position = float4(p.x / u.viewport.x * 2 - 1, 1 - p.y / u.viewport.y * 2, 0, 1);
    out.uv = corner;
    return out;
}

static float lanczos2(float x) {
    x = abs(x);
    if (x < 1e-4) return 1;
    if (x >= 2) return 0;
    float a = M_PI_F * x;
    return 2 * sin(a) * sin(a * 0.5) / (a * a);
}

// Resamples a page to the screen with a Lanczos kernel sized to the reduction.
// Plain bilinear skips pixels when a page is shown smaller than its scan, which
// is nearly always, and that is what makes small lettering look broken.
static float3 resample(texture2d<float> tex, float2 uv, float2 texelsPerPixel) {
    float ratio = max(max(texelsPerPixel.x, texelsPerPixel.y), 1e-3);
    float level = clamp(floor(log2(ratio) - 0.1), 0.0, float(tex.get_num_mip_levels() - 1));
    uint lod = uint(level);
    float2 size = float2(tex.get_width(lod), tex.get_height(lod));
    float scale = max(ratio / exp2(level), 1.0);

    float2 centre = uv * size - 0.5;
    int radius = min(int(ceil(2 * scale)), 6);
    int2 base = int2(floor(centre));
    int2 last = int2(size) - 1;

    float wx[13], wy[13];
    for (int i = 0; i <= 2 * radius; i++) {
        float2 d = (float2(base + i - radius) - centre) / scale;
        wx[i] = lanczos2(d.x);
        wy[i] = lanczos2(d.y);
    }
    float3 sum = 0;
    float total = 0;
    for (int y = 0; y <= 2 * radius; y++) {
        if (wy[y] == 0) continue;
        for (int x = 0; x <= 2 * radius; x++) {
            float w = wx[x] * wy[y];
            if (w == 0) continue;
            int2 at = clamp(base + int2(x, y) - radius, int2(0), last);
            sum += tex.read(uint2(at), lod).rgb * w;
            total += w;
        }
    }
    float3 c = sum / total;

    // When enlarging, keep the result within its neighbours so ink lines get no halo.
    if (ratio < 1) {
        float3 lo = 1, hi = 0;
        for (int y = 0; y <= 1; y++) for (int x = 0; x <= 1; x++) {
            float3 t = tex.read(uint2(clamp(base + int2(x, y), int2(0), last)), lod).rgb;
            lo = min(lo, t); hi = max(hi, t);
        }
        c = clamp(c, lo, hi);
    }
    return saturate(c);
}

fragment float4 pageFragment(PageVertex in [[stage_in]],
                             constant PageUniforms &u [[buffer(0)]],
                             texture2d<float> tex [[texture(0)]]) {
    float alpha = u.opacity;
    if (u.clip.z > 0) {
        alpha *= saturate(u.clip.z - distance(in.position.xy, u.clip.xy) + 0.5);
        if (alpha <= 0) discard_fragment();
    }
    if (u.cutout > 0.5) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_zero);
        return tex.sample(smooth, in.uv) * alpha;
    }
    float3 c;
    if (u.fast > 0.5) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
        c = tex.sample(smooth, in.uv).rgb;
    } else {
        c = resample(tex, in.uv, float2(tex.get_width(), tex.get_height()) / u.rect.zw);
    }
    c = saturate((c - u.black) / max(u.white - u.black, 0.05));
    if (u.dim > 0) {
        float2 px = u.rect.zw;
        float2 d = max(u.spotlight.xy - in.uv, in.uv - (u.spotlight.xy + u.spotlight.zw)) * px;
        c *= 1 - u.dim * smoothstep(-2.0, 18.0, max(d.x, d.y));
    }
    return float4(c * alpha, alpha);
}

// The loupe's black backing and white ring.
struct RingUniforms {
    float4 circle;      // centre x, y, radius, ring width (pixels)
    float2 viewport;
    float opacity;
    float ring;         // 0 = filled disc with shadow, 1 = ring
};

struct RingVertex {
    float4 position [[position]];
};

vertex RingVertex ringVertex(uint id [[vertex_id]], constant RingUniforms &u [[buffer(0)]]) {
    float2 corner = float2(id & 1, id >> 1) * 2 - 1;
    float2 p = u.circle.xy + corner * (u.circle.z + 48);
    RingVertex out;
    out.position = float4(p.x / u.viewport.x * 2 - 1, 1 - p.y / u.viewport.y * 2, 0, 1);
    return out;
}

fragment float4 ringFragment(RingVertex in [[stage_in]], constant RingUniforms &u [[buffer(0)]]) {
    float d = distance(in.position.xy, u.circle.xy) - u.circle.z;
    if (u.ring > 0.5) {
        float a = saturate(u.circle.w * 0.5 + 0.5 - abs(d + u.circle.w * 0.5)) * u.opacity;
        return float4(float3(a), a);
    }
    float inside = saturate(0.5 - d);
    float shadow = 0.45 * exp(-max(d, 0.0) * max(d, 0.0) / 500.0) * (1 - inside);
    return float4(0, 0, 0, (inside + shadow) * u.opacity);
}
