enum GalaxyShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Star { float r; float theta; float y; float size; packed_float3 color; float twinkle; };

    struct Uniforms {
        float4x4 viewProj;
        float4 camPos;
        float2 resolution;
        float time;
        float spin;
        float pointScale;
        int shockCount;
        float2 _pad;
        float4 shocks[4];
        float4 coreScreen;
    };

    struct SkyOut { float4 position [[position]]; float2 uv; };

    vertex SkyOut sky_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        SkyOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    static float hash(float2 p) { return fract(sin(dot(p, float2(41.3, 289.1))) * 43758.5453); }
    static float vnoise(float2 p) {
        float2 i = floor(p), f = fract(p); float2 w = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), w.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), w.x), w.y);
    }

    fragment float4 sky_fragment(SkyOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        float aspect = u.resolution.x / max(u.resolution.y, 1.0);
        float2 p = float2(in.uv.x * aspect, in.uv.y);
        float3 col = mix(float3(0.010, 0.012, 0.030), float3(0.030, 0.020, 0.060), in.uv.y);
        // Faint nebula wisps.
        float n = vnoise(p * 2.0 + u.time * 0.003) * 0.6 + vnoise(p * 5.0 - u.time * 0.002) * 0.4;
        col += float3(0.05, 0.02, 0.08) * smoothstep(0.55, 0.9, n);
        // Glow of the galactic core.
        if (u.coreScreen.z > 0.5) {
            float2 c = float2(u.coreScreen.x * aspect, u.coreScreen.y);
            float d = length(p - c);
            col += float3(1.0, 0.78, 0.50) * (0.35 * exp(-d * 10.0) + 0.08 * exp(-d * 2.5));
        }
        return float4(col, 1.0);
    }

    struct StarOut { float4 position [[position]]; float size [[point_size]]; float3 color; };

    vertex StarOut star_vertex(uint vid [[vertex_id]], const device Star* stars [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]]) {
        Star s = stars[vid];
        // Density-wave look: the arm pattern turns almost rigidly, inner stars a little faster.
        float omega = 0.05 * u.spin * (1.0 + 0.12 / (0.3 + s.r));
        float a = s.theta + u.time * omega;
        float3 w = float3(s.r * cos(a), s.y, s.r * sin(a));
        StarOut o;
        o.position = u.viewProj * float4(w, 1.0);
        float depth = max(o.position.w, 0.1);

        float twinkle = 0.75 + 0.25 * sin(u.time * 1.7 + s.twinkle * 9.0);
        float boost = 0.0;
        for (int i = 0; i < u.shockCount; i++) {
            float4 sh = u.shocks[i];
            float age = u.time - sh.z;
            if (age < 0.0 || age > 6.0) continue;
            float d = length(w.xz - sh.xy);
            float front = age * 0.55;
            boost += exp(-pow((d - front) * 7.0, 2.0)) * (1.0 - age / 6.0) * 3.0;
        }
        o.size = clamp(s.size * (1.0 + boost * 0.8) * 10.0 * u.pointScale / depth, 1.5, 40.0);
        o.color = float3(s.color) * twinkle * (0.55 + boost) * (3.0 / depth) * (0.8 + 0.5 * smoothstep(0.3, 1.5, s.r));
        return o;
    }

    fragment float4 star_fragment(StarOut in [[stage_in]], float2 pc [[point_coord]]) {
        float d = length(pc - 0.5) * 2.0;
        float glow = exp(-d * d * 5.0) * 0.85 + exp(-d * 14.0) * 0.6;
        if (glow < 0.01) discard_fragment();
        return float4(in.color * glow, 0.0);
    }
    """
}
