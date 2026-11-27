enum AquariumShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4x4 viewProj;
        float4x4 invViewProj;
        float4 camPos;
        float2 resolution;
        float time;
        float fogDensity;
    };

    struct FishVertex { packed_float3 pos; packed_float3 normal; float part; };   // part: 0 body, 1 fin
    struct FishInstance { float4 posScale; float4 dirPhase; float4 color; };     // xyz+scale, dir xyz+phase, rgb+pattern

    constant float3 waterDeep = float3(0.02, 0.16, 0.30);
    constant float3 waterTop  = float3(0.10, 0.45, 0.62);

    static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    static float vnoise(float2 p) {
        float2 i = floor(p), f = fract(p); float2 w = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), w.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), w.x), w.y);
    }
    static float caustic(float2 p, float t) {
        float c = 0.0;
        float2 q = p;
        for (int i = 0; i < 3; i++) {
            q += float2(sin(q.y * 1.7 + t * 0.6 + float(i)), cos(q.x * 1.5 - t * 0.5 + float(i) * 1.3)) * 0.35;
            c += abs(sin(q.x * 2.1) * sin(q.y * 2.3));
        }
        return pow(1.0 - saturate(c / 3.0), 6.0);
    }
    static float3 waterAt(float y) { return mix(waterDeep, waterTop, saturate(y * 0.5 + 0.5)); }

    // ---------- background: water volume, light shafts, sand floor, kelp ----------
    struct BgOut { float4 position [[position]]; float2 ndc; };
    vertex BgOut bg_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
        BgOut o; o.position = float4(p, 1.0, 1.0); o.ndc = p; return o;
    }

    fragment float4 bg_fragment(BgOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        float4 a = u.invViewProj * float4(in.ndc, 0.0, 1.0); a /= a.w;
        float4 b = u.invViewProj * float4(in.ndc, 1.0, 1.0); b /= b.w;
        float3 ro = a.xyz, rd = normalize(b.xyz - a.xyz);
        float3 col = waterAt(rd.y * 2.0);

        // God rays: slanted bright bands near the top, drifting.
        float2 sp = in.ndc;
        float rays = vnoise(float2(sp.x * 6.0 + sp.y * 2.0 + u.time * 0.15, 0.5)) * vnoise(float2(sp.x * 13.0 + sp.y * 4.0 - u.time * 0.1, 3.0));
        col += float3(0.55, 0.80, 0.85) * rays * smoothstep(-0.6, 1.0, sp.y) * 0.35;

        float3 water = col;

        // Sand floor (plane y = -0.85) with caustics; fades into the water colour with distance.
        if (rd.y < -0.001) {
            float t = (-0.85 - ro.y) / rd.y;
            if (t > 0.0) {
                float3 hp = ro + rd * t;
                float3 sand = float3(0.76, 0.68, 0.50) * (0.85 + 0.15 * vnoise(hp.xz * 9.0));
                sand += float3(0.9, 1.0, 0.95) * caustic(hp.xz * 2.2, u.time) * 0.55;
                // Round pebbles: one per cell at a random spot.
                float2 cell = floor(hp.xz * 10.0), f = fract(hp.xz * 10.0);
                float2 c = float2(hash(cell), hash(cell + 7.1)) * 0.6 + 0.2;
                float pr = 0.12 + 0.12 * hash(cell + 3.3);
                float pebble = step(0.86, hash(cell + 1.7)) * smoothstep(pr, pr * 0.7, length(f - c));
                sand = mix(sand, float3(0.42, 0.40, 0.38) * (0.8 + 0.4 * hash(cell + 5.0)), pebble);
                float fog = 1.0 - exp(-t * u.fogDensity * 1.4);
                col = mix(sand, water, fog);
            }
        }

        // Kelp clumps rooted in the far sand (behind the fish): tapered, leafy, swaying, water-tinted.
        float kx = sp.x * 5.0;
        float kid = floor(kx);
        if (hash(float2(kid, 9.0)) > 0.45) {
            float base = -0.42 + 0.14 * hash(float2(kid, 4.0));
            float top = base + 0.35 + 0.45 * hash(float2(kid, 2.0));
            float h = saturate((sp.y - base) / (top - base));          // 0 at root, 1 at tip
            float sway = 0.18 * sin(u.time * 0.7 + kid * 1.7 + h * 2.5) * h * h;
            float cx = 0.5 + 0.25 * (hash(float2(kid, 6.0)) - 0.5) + sway;
            float halfW = (0.10 * (1.0 - h) + 0.02) * (1.0 + 0.35 * sin(h * 38.0 + kid));   // leafy edge
            float blade = step(base, sp.y) * step(sp.y, top) * smoothstep(halfW, halfW * 0.6, abs(fract(kx) - cx));
            float3 kelp = mix(float3(0.10, 0.38, 0.20), water, 0.45 + 0.25 * (1.0 - h));
            kelp *= 0.8 + 0.3 * sin(h * 38.0 + kid);                  // leaf shading
            col = mix(col, kelp, blade * 0.92);
        }
        return float4(col, 1.0);
    }

    // ---------- fish ----------
    struct FishOut { float4 position [[position]]; float3 worldN; float3 worldP; float3 color; float pattern; float2 local; float part; };

    vertex FishOut fish_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               const device FishVertex* verts [[buffer(0)]],
                               const device FishInstance* inst [[buffer(1)]],
                               constant Uniforms& u [[buffer(2)]]) {
        FishVertex v = verts[vid];
        FishInstance f = inst[iid];
        float3 p = float3(v.pos);
        float3 n = float3(v.normal);
        // Swim wave: lateral (z) offset grows toward the tail (x < 0).
        float back = saturate(0.5 - p.x);
        float wave = sin(f.dirPhase.w - p.x * 7.0) * 0.12 * back * back;
        p.z += wave;
        n = normalize(n + float3(-cos(f.dirPhase.w - p.x * 7.0) * 0.84 * back * back, 0, 0) * 0.3);

        // Orient: local +x along dir.
        float3 fwd = normalize(f.dirPhase.xyz);
        float3 side = normalize(cross(float3(0, 1, 0), fwd));
        float3 up = cross(fwd, side);
        float3x3 m = float3x3(fwd, up, side);
        float3 world = m * p * f.posScale.w + f.posScale.xyz;

        FishOut o;
        o.position = u.viewProj * float4(world, 1.0);
        o.worldN = normalize(m * n);
        o.worldP = world;
        o.color = f.color.rgb;
        o.pattern = f.color.a;
        o.local = p.xy;
        o.part = v.part;
        return o;
    }

    fragment float4 fish_fragment(FishOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        float3 n = normalize(in.worldN);
        float3 L = normalize(float3(0.3, 1.0, 0.4));
        float3 V = normalize(u.camPos.xyz - in.worldP);
        float diff = 0.45 + 0.55 * saturate(dot(n, L));
        float rim = pow(1.0 - saturate(dot(n, V)), 3.0);
        float spec = pow(saturate(dot(reflect(-L, n), V)), 24.0);

        float3 base = in.color;
        int pat = int(in.pattern + 0.5);
        float2 q = in.local;
        if (pat == 1) {                                  // neon stripe along the body
            float band = smoothstep(0.02, 0.0, abs(q.y - 0.01) - 0.025);
            base = mix(mix(base, float3(0.9, 0.15, 0.15), step(q.y, -0.02) * step(q.x, 0.15)), float3(0.2, 0.9, 1.0), band);
        } else if (pat == 2) {                           // vertical bars (angelfish / clown-like)
            float bars = step(0.5, fract(q.x * 4.0 + 0.2));
            base = mix(base, float3(0.95, 0.95, 0.92), bars * 0.85);
        } else if (pat == 3) {                           // spotted
            float sp = step(0.8, hash(floor(q * 30.0)));
            base = mix(base, base * 0.4, sp);
        }
        // Belly lighter, back darker.
        base *= 0.75 + 0.35 * saturate(q.y * 3.0 + 0.5);
        float3 col = base * diff + float3(1.0) * spec * 0.35 + waterTop * rim * 0.5;
        float alpha = in.part > 0.5 ? 0.75 : 1.0;
        if (in.part > 0.5) col = mix(col, waterTop, 0.25);

        float dist = length(u.camPos.xyz - in.worldP);
        float fog = 1.0 - exp(-dist * u.fogDensity);
        col = mix(col, waterAt(in.worldP.y), fog);
        return float4(col * alpha, alpha);
    }

    // ---------- particles: bubbles (kind 0) and food (kind 1) ----------
    struct Particle { packed_float3 pos; float kind; };
    struct POut { float4 position [[position]]; float size [[point_size]]; float kind; float fog; };

    vertex POut particle_vertex(uint vid [[vertex_id]], const device Particle* ps [[buffer(0)]],
                                constant Uniforms& u [[buffer(1)]]) {
        Particle p = ps[vid];
        POut o;
        o.position = u.viewProj * float4(float3(p.pos), 1.0);
        float depth = max(o.position.w, 0.1);
        o.kind = p.kind;
        o.size = clamp((p.kind > 0.5 ? 14.0 : 10.0) * u.resolution.y / 1117.0 / depth, 2.0, 30.0);
        o.fog = 1.0 - exp(-depth * u.fogDensity);
        return o;
    }

    fragment float4 particle_fragment(POut in [[stage_in]], float2 pc [[point_coord]]) {
        float d = length(pc - 0.5) * 2.0;
        if (d > 1.0) discard_fragment();
        if (in.kind > 0.5) {                               // food pellet
            float3 c = mix(float3(0.55, 0.32, 0.15), float3(0.85, 0.6, 0.3), 1.0 - d);
            return float4(c * (1.0 - in.fog * 0.6), 1.0);
        }
        float ring = smoothstep(0.65, 0.95, d) * (1.0 - smoothstep(0.95, 1.0, d));
        float hi = smoothstep(0.35, 0.0, length(pc - float2(0.35, 0.35)));
        float a = (ring * 0.6 + hi * 0.8) * (1.0 - in.fog);
        return float4(float3(0.85, 0.95, 1.0) * a, a);
    }
    """
}
