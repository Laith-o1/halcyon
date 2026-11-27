// Rain on Glass: drops slide down a fogged window in front of blurred city lights.
// Click to wipe a clear patch; it fogs over again within ~6 s. params: 0 rain, 1 fog

static float h11(float n) { return fract(sin(n * 127.1) * 43758.5453); }
static float h21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

// Out-of-focus city at night: soft bokeh discs over a dusk gradient.
static float3 city(float2 uv, float t, float soft) {
    float3 col = mix(float3(0.10, 0.08, 0.18), float3(0.02, 0.03, 0.07), uv.y);
    col += float3(0.35, 0.18, 0.10) * smoothstep(0.45, 1.0, uv.y) * 0.6;          // street glow
    for (int i = 0; i < 28; i++) {
        float fi = float(i);
        float2 c = float2(h11(fi * 3.1), 0.35 + 0.6 * h11(fi * 7.7));
        float r = 0.025 + 0.05 * h11(fi * 1.9);
        float3 lc = mix(float3(1.0, 0.65, 0.3), float3(0.4, 0.7, 1.0), h11(fi * 5.3));
        if (h11(fi * 9.1) > 0.8) lc = float3(1.0, 0.25, 0.25);
        float flick = 0.75 + 0.25 * sin(t * (0.5 + h11(fi)) + fi);
        float edge = mix(r * 0.85, r * 0.35, soft);            // fog blurs the bokeh edges
        col += lc * smoothstep(r, edge, length(uv - c)) * mix(0.75, 0.38, soft) * flick;
    }
    return col;
}

// One layer of drops: static beads + sliding drops with trails. Returns (offset.xy, wetness).
static float3 drops(float2 uv, float t, float scale, float speed) {
    float2 aspect = float2(1.0, 2.0);
    float2 g = uv * scale * aspect;
    float2 id = floor(g);
    float n = h21(id);
    float2 st = fract(g) - 0.5;
    float x = (n - 0.5) * 0.7;
    float tt = t * speed + n * 6.28;
    // Slide with a stop-start rhythm, like real drops.
    float y = -fract(tt * 0.12 + n) * 1.4 + 0.7;
    y += 0.06 * sin(tt * 3.0 + sin(tt * 1.7));
    float2 p = (st - float2(x, y)) / aspect;
    float d = length(p);
    float drop = smoothstep(0.06, 0.035, d);
    float trail = smoothstep(0.035, 0.0, abs(st.x - x)) * smoothstep(-0.02, 0.05, st.y - y) * (st.y < 0.5 ? 1.0 : 0.0);
    float beads = smoothstep(0.025, 0.0, length((fract(st * float2(1.0, 6.0)) - 0.5) / float2(6.0, 1.0) * float2(1.0, 6.0))) * trail;
    float2 off = p * drop * 6.0;
    return float3(off, saturate(drop + beads * 0.6 + trail * 0.12));
}

float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    float rain = param(u, 0), fogK = param(u, 1);
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float2 p = float2(uv.x * aspect, uv.y);
    float t = u.time;

    float3 l1 = drops(p, t * rain, 6.0, 1.0);
    float3 l2 = drops(p * 1.7 + 3.1, t * rain, 6.0, 1.3);
    float3 l3 = drops(p * 2.9 + 7.3, t * rain * 0.6, 7.0, 0.8) * float3(1, 1, 0.5);
    float2 off = l1.xy + l2.xy * 0.7 + l3.xy * 0.4;
    float wet = saturate(l1.z + l2.z * 0.8 + l3.z * 0.6);

    // Wiped patches from clicks fade back to fog over ~6 s.
    float wipe = 0.0;
    for (int i = 0; i < u.clickCount; i++) {
        float age = t - u.clicks[i].z;
        if (age < 0.0 || age > 6.0) continue;
        float2 c = float2(u.clicks[i].x * aspect, u.clicks[i].y);
        float shape = smoothstep(0.16, 0.10, length((p - c) / float2(1.0, 0.7)));
        wipe = max(wipe, shape * (1.0 - smoothstep(2.0, 6.0, age)));
    }

    // Drops act as lenses: they show a sharp, slightly magnified, brighter view.
    float3 sharp = city(uv - off * 1.2, t, 0.0) * 1.25;
    float3 blurred = city(uv + 0.003 * float2(sin(uv.y * 40.0), cos(uv.x * 40.0)), t, 1.0);
    float3 fogCol = mix(blurred, blurred * 0.7 + float3(0.13, 0.14, 0.18), fogK);
    float clear = saturate(wet + wipe);
    float3 col = mix(fogCol, sharp, clear);
    // Rim light on each drop (light catching the curved edge, top-left).
    float rim = saturate(length(off) * 2.5) * saturate(wet);
    col += float3(0.85, 0.9, 1.0) * rim * 0.18;
    return float4(saturate(col), 1.0);
}
