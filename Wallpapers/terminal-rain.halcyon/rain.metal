// Terminal Rain: columns of procedural 5x7 glyphs falling at different speeds.
// Click sends a bright pulse through the columns. params: 0 speed, 1 glyph size, 2 hue

static float h21(float2 p) { return fract(sin(dot(p, float2(41.3, 289.1))) * 43758.5453); }

static float3 hsv(float h, float s, float v) {
    float3 k = clamp(abs(fract(h + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    return v * mix(float3(1.0), k, s);
}

// A random 5x7 bitmap glyph, changing over time.
static float glyph(float2 cellUV, float seed) {
    float2 g = floor(cellUV * float2(5.0, 7.0));
    if (g.x < 0.0 || g.x > 4.0 || g.y < 0.0 || g.y > 6.0) return 0.0;
    float2 m = float2(min(g.x, 4.0 - g.x), g.y);                   // mirror for a symbol-ish look
    return step(0.5, h21(m + seed * 13.7));
}

float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    float speed = param(u, 0), size = param(u, 1), hue = param(u, 2);
    float cellPx = 16.0 * size;
    float2 grid = u.resolution / cellPx;
    float2 cell = floor(uv * grid);
    float2 inCell = fract(uv * grid);
    float col = cell.x;

    float colSpeed = (0.4 + h21(float2(col, 1.0))) * speed;
    float headY = fract(u.time * colSpeed * 0.12 + h21(float2(col, 2.0))) * (grid.y + 30.0) - 15.0;
    float dist = headY - cell.y;                                    // rows behind the head
    float tail = 18.0 + 14.0 * h21(float2(col, 3.0));
    float bright = (dist >= 0.0 && dist < tail) ? pow(1.0 - dist / tail, 1.8) : 0.0;

    float seed = h21(cell + floor(u.time * (2.0 + 6.0 * h21(cell))));
    float on = glyph(inCell * 1.2 - 0.1, seed);

    float pulse = 0.0;
    for (int i = 0; i < u.clickCount; i++) {
        float age = u.time - u.clicks[i].z;
        if (age < 0.0 || age > 3.0) continue;
        float2 c = u.clicks[i].xy * grid;
        float d = length(cell - c) - age * 30.0;
        pulse += exp(-d * d * 0.02) * (1.0 - age / 3.0);
    }

    float3 base = hsv(hue, 0.85, 1.0);
    float3 c = base * on * (bright * 0.9 + pulse * 0.8);
    if (dist >= 0.0 && dist < 1.0) c = mix(c, float3(0.85, 1.0, 0.9), on);   // white-hot head
    c += base * 0.015;                                                       // faint screen glow
    return float4(saturate(c), 1.0);
}
