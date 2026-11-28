// Metal source for the Koi Pond scene. Compiled at runtime (no build-time Metal step needed).
// Everything is drawn procedurally: no bitmap assets, so the art is entirely our own.

enum KoiPondShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct PondUniforms {
        float2 resolution;
        float aspect;
        float time;
        int clickCount;
        float rippleK;
        float waterSpeed;
        float pixel;          // pixel-art cell size in drawable pixels
        float4 clicks[8];     // xy pond coords, z click time
    };

    struct Sprite {
        float2 pos;           // pond coords: x 0..aspect, y 0..1 (top-left origin)
        float2 dir;           // facing direction (unit)
        float len;            // body length in pond units
        float bend;           // body curvature (turning)
        float phase;          // tail swing phase
        float kind;           // 0-5 koi varieties, 8 koi shadow, 10 lily pad, 11 pad shadow
        float seed;
        float alpha;
        float2 _pad;
    };

    struct VOut { float4 position [[position]]; float2 uv; };

    vertex VOut pond_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    // ---------- noise helpers ----------
    static float hash1(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    static float2 hash2(float2 p) {
        p = float2(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3)));
        return fract(sin(p) * 43758.5453);
    }
    static float vnoise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 w = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash1(i), hash1(i + float2(1, 0)), w.x),
                   mix(hash1(i + float2(0, 1)), hash1(i + float2(1, 1)), w.x), w.y);
    }
    static float cellEdge(float2 p, float t) {
        float2 i = floor(p), f = fract(p);
        float d1 = 8.0, d2 = 8.0;
        for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++) {
            float2 g = float2(x, y);
            float2 o = 0.5 + 0.42 * sin(t + 6.2831 * hash2(i + g));
            float d = length(g + o - f);
            if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
        }
        return d2 - d1;
    }

    // ---------- water ----------
    fragment float4 water_fragment(VOut in [[stage_in]], constant PondUniforms& u [[buffer(0)]]) {
        float2 p = float2(in.uv.x * u.aspect, in.uv.y);
        float t = u.time * u.waterSpeed;

        float2 disp = 0.0; float ring = 0.0;
        for (int i = 0; i < u.clickCount; i++) {
            float4 c = u.clicks[i];
            float age = u.time - c.z;
            if (age < 0.0 || age > 4.0) continue;
            float2 d = p - c.xy;
            float r = length(d);
            float front = 0.03 + age * 0.16;
            float fade = (1.0 - age / 4.0);
            float w = exp(-pow((r - front) * 40.0, 2.0)) * fade * u.rippleK;
            disp += normalize(d + 1e-5) * w * 0.010;
            ring += w;
        }
        p += disp;

        float2 q = p * 3.0;
        q += 0.22 * float2(sin(q.y * 1.3 + t * 0.7), sin(q.x * 1.1 - t * 0.6));
        q += 0.10 * float2(sin(q.y * 3.1 - t), cos(q.x * 2.7 + t * 0.8));
        float c1 = 1.0 - smoothstep(0.0, 0.045, cellEdge(q, t * 0.8));
        float c2 = 1.0 - smoothstep(0.0, 0.05, cellEdge(q * 1.9 + 5.3, t * 1.1));
        float caustic = c1 * c1 * 0.30 + c2 * 0.12;

        // Broad wavy shadow bands (like light through a rippled surface): diagonal stripes that
        // snake in an S-shape and drift slowly.
        float2 dirA = normalize(float2(0.75, 0.66)), dirB = float2(-dirA.y, dirA.x);
        float along = dot(p, dirB), across = dot(p, dirA);
        float wavy = across * 22.0 + sin(along * 9.0 + t * 0.35) * 2.2 + sin(along * 3.1 - t * 0.2) * 1.2;
        float band = smoothstep(0.35, 0.95, sin(wavy)) ;      // thin snaking dark stripes
        float3 deep    = float3(0.10, 0.60, 0.74);
        float3 shallow = float3(0.30, 0.80, 0.86);
        float3 col = mix(shallow, deep, band * 0.6);
        col += float3(0.85, 0.98, 1.0) * caustic;
        col += float3(1.0) * saturate(ring) * 0.45;
        return float4(saturate(col), 1.0);
    }

    // ---------- cached water composite ----------
    fragment float4 copy_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
        constexpr sampler smp(filter::nearest, address::clamp_to_edge);
        return tex.sample(smp, in.uv);
    }

    // ---------- sprites (koi, lily pads, shadows) ----------
    struct SOut {
        float4 position [[position]];
        float2 local;
        float kind; float seed; float bend; float phase; float alpha; float cell;
    };

    vertex SOut sprite_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                              constant PondUniforms& u [[buffer(0)]],
                              constant Sprite* sprites [[buffer(1)]]) {
        const float2 corners[6] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,-1), float2(1,1), float2(-1,1) };
        Sprite s = sprites[iid];
        bool isPad = s.kind > 9.5;
        float2 ext = isPad ? float2(0.62, 0.62) : float2(0.64, 0.42);
        float2 local = corners[vid] * ext;
        float2 d = normalize(s.dir);
        float2 n = float2(-d.y, d.x);
        float2 w = s.pos + (d * local.x + n * local.y) * s.len;
        SOut o;
        o.position = float4(w.x / u.aspect * 2.0 - 1.0, 1.0 - w.y * 2.0, 0.0, 1.0);
        o.local = local;
        o.kind = s.kind; o.seed = s.seed; o.bend = s.bend; o.phase = s.phase; o.alpha = s.alpha;
        o.cell = u.pixel / max(s.len * u.resolution.y, 1.0);
        return o;
    }

    static float bodyHalfWidth(float x) {
        float t = (x + 0.30) / 0.80;
        if (t <= 0.0 || t >= 1.0) return -1.0;
        return 0.028 + 0.125 * pow(sin(3.14159 * pow(t, 1.45)), 0.6);
    }

    // Center-line offset: turning curve + tail swing growing toward the tail.
    static float spine(float x, float bend, float phase) {
        float back = 0.5 - x;
        return bend * back * back * 0.55 + sin(phase - x * 6.0) * 0.045 * back * back;
    }

    // Returns: x = body coverage, y = fin coverage, z = outline flag
    static float3 koiShape(float2 L, float cell, float bend, float phase) {
        float x = L.x;
        float y = L.y - spine(x, bend, phase);
        float hw = bodyHalfWidth(x);
        float body = (hw > 0.0 && abs(y) < hw) ? 1.0 : 0.0;
        float outline = (body > 0.0 && hw > cell * 2.5 && hw - abs(y) < cell * 1.05) ? 1.0 : 0.0;

        float tx = -0.28 - x;                                   // 0 at tail root
        float tailW = 0.015 + tx * 0.95;
        float tail = (tx > 0.0 && tx < 0.23 && abs(y) < tailW && !(tx > 0.16 && abs(y) < (tx - 0.16) * 1.8)) ? 1.0 : 0.0;

        float swing = sin(phase * 0.5) * 0.25;
        float2 fp = float2(x - 0.15, abs(y) - (bodyHalfWidth(0.15) + 0.03));
        float a = 0.7 + swing;
        float2 fr = float2(fp.x * cos(a) - fp.y * sin(a), fp.x * sin(a) + fp.y * cos(a));
        float fin = length(fr / float2(0.075, 0.032)) < 1.0 ? 1.0 : 0.0;
        return float3(body, max(tail, fin * (1.0 - body)), outline);
    }

    static float3 koiColor(float kind, float seed, float2 L, float y, float hw) {
        float n = vnoise(L * float2(9.0, 11.0) + seed * 37.0);
        float n2 = vnoise(L * float2(13.0, 7.0) + seed * 91.0 + 4.0);
        float3 white = float3(0.97, 0.96, 0.93), red = float3(0.88, 0.22, 0.14);
        float3 black = float3(0.10, 0.10, 0.12), gold = float3(0.98, 0.74, 0.20);
        float3 brown = float3(0.62, 0.40, 0.24), yellow = float3(0.99, 0.84, 0.25);
        int k = int(kind + 0.5);
        float3 c;
        if (k == 0)      c = n > 0.52 ? red : white;                                   // kohaku
        else if (k == 1) c = n > 0.55 ? red : (n2 > 0.62 ? white : black);             // showa
        else if (k == 2) c = mix(gold, float3(1.0, 0.86, 0.45), n * 0.6);              // ogon
        else if (k == 3) c = mix(brown, float3(0.72, 0.50, 0.32), n * 0.7);            // chagoi
        else if (k == 4) c = (length((L - float2(0.32, 0.0)) / float2(0.09, 0.07)) < 1.0) ? red : white; // tancho
        else             c = n > 0.55 ? black : yellow;                                // yellow/black
        // Rounded body shading + spine highlight.
        float side = saturate(abs(y) / max(hw, 1e-3));
        c *= 0.80 + 0.20 * (1.0 - side * side);
        return c;
    }

    fragment float4 sprite_fragment(SOut in [[stage_in]]) {
        float cell = in.cell;
        float2 L = (floor(in.local / cell) + 0.5) * cell;     // pixel-art quantization
        int kind = int(in.kind + 0.5);

        if (kind <= 8) {
            float3 shape = koiShape(L, cell, in.bend, in.phase);
            if (shape.x + shape.y <= 0.0) discard_fragment();
            if (kind == 8) { float sa = 0.22 * in.alpha; return float4(float3(0.02, 0.18, 0.24) * sa, sa); }

            float y = L.y - spine(L.x, in.bend, in.phase);
            float hw = bodyHalfWidth(L.x);
            float3 c;
            float a = 1.0;
            if (shape.x > 0.0) {
                c = koiColor(in.kind, in.seed, L, y, hw);
                if (shape.z > 0.0) c *= 0.72;                                    // outline pixels
                // Eyes.
                if (abs(L.x - 0.36) < cell * 0.75 && abs(abs(y) - 0.06) < cell * 0.75) c = float3(0.06);
            } else {
                // Translucent fins/tail tinted by the variety.
                c = mix(koiColor(in.kind, in.seed, L * 0.5, 0.0, 1.0), float3(1.0), 0.35);
                a = 0.72;
            }
            return float4(c * a * in.alpha, a * in.alpha);   // premultiplied
        }

        // Floating petal: a small teardrop with a notch.
        if (kind == 12) {
            float2 q = L / float2(0.55, 0.38);
            float d = length(q - float2(0.15, 0.0)) - (0.55 - 0.25 * q.x);
            bool notch = q.x > 0.45 && abs(q.y) < 0.12;
            if (d > 0.0 || notch) discard_fragment();
            float3 c = mix(float3(0.99, 0.78, 0.86), float3(0.96, 0.52, 0.68), saturate(-q.x * 0.6 + 0.4));
            if (d > -cell * 1.6) c *= 0.85;
            return float4(c * 0.95 * in.alpha, 0.95 * in.alpha);
        }

        // Turtle (13) and its shadow (14): shell, head, paddling flippers.
        if (kind == 13 || kind == 14) {
            float swing = sin(in.phase) * 0.5;
            float2 shellR = float2(0.30, 0.24);
            bool shell = length(L / shellR) < 1.0;
            bool head = length((L - float2(0.40, 0.0)) / float2(0.10, 0.08)) < 1.0;
            bool tail = length((L - float2(-0.33, 0.0)) / float2(0.07, 0.03)) < 1.0;
            bool flip = false;
            for (int i = 0; i < 4; i++) {
                float sx = i < 2 ? 0.17 : -0.17, sy = (i % 2 == 0) ? 1.0 : -1.0;
                float a = (i < 2 ? 0.6 : -0.5) + swing * (i < 2 ? 1.0 : -0.7) * sy;
                float2 p = L - float2(sx, 0.24 * sy);
                float2 r = float2(p.x * cos(a) + p.y * sin(a) * sy, -p.x * sin(a) * sy + p.y * cos(a));
                flip = flip || length(r / float2(0.12, 0.05)) < 1.0;
            }
            if (!(shell || head || tail || flip)) discard_fragment();
            if (kind == 14) { float sa = 0.22 * in.alpha; return float4(float3(0.02, 0.18, 0.24) * sa, sa); }
            float3 skin = float3(0.47, 0.62, 0.35);
            float3 c = skin;
            if (shell) {
                float2 g = L * 9.0;
                float2 cellId = floor(g + float2(0.0, fmod(floor(g.x), 2.0) * 0.5));
                float plate = hash1(cellId + 3.0);
                c = mix(float3(0.33, 0.42, 0.20), float3(0.48, 0.55, 0.26), plate);
                if (length(L / shellR) > 1.0 - cell * 5.0) c = float3(0.26, 0.33, 0.16);
            }
            if (head && abs(L.y) > 0.025 && abs(L.y) < 0.045 && L.x > 0.43) c = float3(0.05);
            return float4(c * in.alpha, in.alpha);
        }

        // Music / click ring: a thin soft white circle (not pixelated).
        if (kind == 17) {
            float rr = length(in.local);
            float w = in.cell * 0.55;                     // about two screen pixels
            float line = exp(-pow((rr - 0.5) / w, 2.0));
            float glow = exp(-pow((rr - 0.5) / (w * 6.0), 2.0)) * 0.25;
            float a = saturate(line * 0.85 + glow) * in.alpha;
            if (a < 0.003) discard_fragment();
            return float4(float3(1.0) * a, a);
        }

        // Pufferfish (15) and its shadow (16): round spiky body, little fins, big eyes.
        if (kind == 15 || kind == 16) {
            float flap = sin(in.phase * 1.6) * 0.06;
            float rr = length(L);
            float ang = atan2(L.y, L.x);
            float spikes = 0.31 + 0.035 * step(0.5, fract(ang * 14.0 / 6.2831));
            bool body = rr < spikes;
            bool tail = L.x < -0.26 && L.x > -0.46 && abs(L.y) < (-0.26 - L.x) * 0.9 + 0.02;
            bool fins = length((float2(L.x - 0.05, abs(L.y) - 0.30 - flap)) / float2(0.08, 0.05)) < 1.0;
            if (!(body || tail || fins)) discard_fragment();
            if (kind == 16) { float sa = 0.22 * in.alpha; return float4(float3(0.02, 0.18, 0.24) * sa, sa); }
            float3 c = float3(0.93, 0.80, 0.55);
            if (body) {
                if (rr > 0.31) c = float3(0.55, 0.42, 0.28);                       // spike tips
                else {
                    c = mix(c, float3(1.0, 0.95, 0.85), saturate(-L.x * 1.5 + 0.2) * 0.4);
                    if (hash1(floor(L * 12.0) + in.seed * 5.0) > 0.78) c = float3(0.50, 0.36, 0.22);   // spots
                    if (rr > 0.31 - cell * 1.2) c *= 0.75;                         // outline
                }
                float2 e = float2(L.x - 0.16, abs(L.y) - 0.13);
                if (length(e) < 0.065) c = float3(1.0);
                if (length(e - float2(0.015, 0.0)) < 0.035) c = float3(0.05);
            } else {
                c = float3(0.95, 0.85, 0.62) * 0.9;
            }
            return float4(c * in.alpha, in.alpha);
        }

        // Lily pads.
        float r = length(L);
        float ang = atan2(L.y, L.x);
        float notchDir = in.seed * 6.2831;
        float da = abs(atan2(sin(ang - notchDir), cos(ang - notchDir)));
        bool inside = r < 0.5 && !(da < 0.28 && r > 0.04);
        if (!inside) discard_fragment();
        if (kind == 11) { float sa = 0.22 * in.alpha; return float4(float3(0.02, 0.18, 0.24) * sa, sa); }

        float3 green = float3(0.33, 0.62, 0.24), dark = float3(0.20, 0.43, 0.16), light = float3(0.50, 0.76, 0.34);
        float3 c = mix(green, light, vnoise(L * 6.0 + in.seed * 9.0) * 0.5);
        float vein = abs(fract((ang + 3.14159) / 6.2831 * 9.0 + in.seed) - 0.5);
        if (vein < 0.06 && r > 0.08 && r < 0.42) c = mix(c, light, 0.6);
        if (r > 0.5 - cell * 1.6) c = dark;

        // Flower on some pads.
        if (in.seed > 0.45) {
            float2 f = L - float2(-0.08, 0.10);
            float fr = length(f);
            float fa = atan2(f.y, f.x);
            float petal = 0.15 + 0.07 * cos(fa * 6.0 + in.seed * 10.0);
            if (fr < petal) {
                float3 pink = float3(0.97, 0.55, 0.70), pale = float3(1.0, 0.85, 0.90);
                c = mix(pink, pale, saturate(1.0 - fr / petal));
                if (fr < 0.045) c = float3(1.0, 0.85, 0.30);
                if (fr > petal - cell * 1.2) c *= 0.8;
            }
        }
        return float4(c * in.alpha, in.alpha);
    }
    """
}
