// Lava Lamp: soft metaballs rising and sinking. Click to add heat (a blob swells there).
// params: 0 speed, 1 colour shift. Smooth content, so it renders at 0.5 px/pt.

static float3 hueShift(float3 c, float h) {
    const float3 k = float3(0.57735);
    float a = h * 6.2831;
    return c * cos(a) + cross(k, c) * sin(a) + k * dot(k, c) * (1.0 - cos(a));
}

float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    float speed = param(u, 0), hue = param(u, 1);
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float2 p = float2(uv.x * aspect, uv.y);
    float t = u.time * speed * 0.25;

    float field = 0.0;
    for (int i = 0; i < 9; i++) {
        float fi = float(i);
        float x = aspect * (0.15 + 0.7 * fract(sin(fi * 12.9898) * 43758.5453));
        x += 0.08 * sin(t * (0.6 + 0.1 * fi) + fi * 2.0);
        // Each blob drifts up and down on its own cycle.
        float y = 0.5 + 0.42 * sin(t * (0.35 + 0.07 * fi) + fi * 1.7);
        float r = 0.07 + 0.05 * fract(fi * 0.618);
        field += r * r / max(dot(p - float2(x, y), p - float2(x, y)), 1e-4);
    }
    for (int i = 0; i < u.clickCount; i++) {
        float age = u.time - u.clicks[i].z;
        if (age < 0.0 || age > 8.0) continue;
        float2 c = float2(u.clicks[i].x * aspect, u.clicks[i].y - age * 0.04);   // heat rises
        float r = 0.10 * smoothstep(0.0, 1.0, age) * (1.0 - age / 8.0);
        field += r * r / max(dot(p - c, p - c), 1e-4);
    }

    float wax = smoothstep(0.9, 1.15, field);
    float rim = smoothstep(0.75, 0.95, field) - wax;
    float3 bg = mix(float3(0.16, 0.03, 0.10), float3(0.42, 0.07, 0.12), uv.y);
    float3 waxCol = mix(float3(1.0, 0.45, 0.10), float3(1.0, 0.80, 0.30), saturate((field - 1.0) * 0.5));
    float3 col = mix(bg, waxCol, wax) + float3(1.0, 0.6, 0.2) * rim * 0.35;
    col += float3(1.0, 0.7, 0.4) * 0.12 * exp(-pow((uv.x - 0.5) * 2.2, 2.0));    // lamp glow
    return float4(saturate(hueShift(col, hue)), 1.0);
}
