// Calm Water: animated pool caustics with click ripples.
// Halcyon shader pack. Contract: float4 wallpaper(float2 uv, constant HalcyonUniforms& u)
// params: 0 speed, 1 caustic size, 2 ripple strength

static float2 hash2(float2 p) {
    p = float2(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3)));
    return fract(sin(p) * 43758.5453);
}

// Distance to the nearest cell border of an animated Voronoi field (F2 - F1).
static float cellEdge(float2 p, float t) {
    float2 i = floor(p), f = fract(p);
    float d1 = 8.0, d2 = 8.0;
    for (int y = -1; y <= 1; y++)
    for (int x = -1; x <= 1; x++) {
        float2 g = float2(x, y);
        float2 o = hash2(i + g);
        o = 0.5 + 0.42 * sin(t + 6.2831 * o);
        float d = length(g + o - f);
        if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
    }
    return d2 - d1;
}

float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    float speed = param(u, 0), size = param(u, 1), rippleK = param(u, 2);
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float2 p = float2(uv.x * aspect, uv.y);
    float t = u.time * speed;

    // Click ripples: expanding rings that bend the water and catch light.
    float2 disp = 0.0;
    float ringLight = 0.0;
    for (int i = 0; i < u.clickCount; i++) {
        float4 c = u.clicks[i];
        float age = u.time - c.z;
        if (age < 0.0 || age > 4.0) continue;
        float2 d = p - float2(c.x * aspect, c.y);
        float r = length(d);
        float front = age * 0.22;
        float w = exp(-pow((r - front) * 28.0, 2.0)) * (1.0 - age / 4.0) * rippleK;
        disp += normalize(d + 1e-5) * w * 0.012;
        ringLight += w;
    }
    p += disp;

    // Gentle large-scale swell so the pattern never looks tiled.
    float2 q = p * 4.0 / size;
    q += 0.15 * float2(sin(q.y * 0.7 + t * 0.6), cos(q.x * 0.6 - t * 0.5));

    float e1 = cellEdge(q, t * 0.9);
    float e2 = cellEdge(q * 1.7 + 3.1, t * 1.2 + 1.7);
    float caustic = pow(1.0 - smoothstep(0.0, 0.16, e1), 2.2) * 0.75
                  + pow(1.0 - smoothstep(0.0, 0.12, e2), 2.0) * 0.35;

    // Depth gradient: deeper (darker) toward the edges.
    float vignette = smoothstep(1.25, 0.25, length(uv - 0.5) * 1.6);
    float3 deep    = float3(0.05, 0.47, 0.62);
    float3 shallow = float3(0.24, 0.74, 0.82);
    float3 col = mix(deep, shallow, 0.55 + 0.45 * vignette);
    col += float3(0.80, 0.97, 1.00) * caustic * 0.55;
    col += float3(0.90, 1.00, 1.00) * saturate(ringLight) * 0.35;
    return float4(saturate(col), 1.0);
}
