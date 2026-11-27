// Pixel City: a skyline that follows your local time of day (u.env.x).
// Dawn, day, dusk and night (lit windows, stars, moon). Cars on the street; click = firework.
// params: 0 pixel size, 1 time shift in hours, 2 traffic

static float h1(float n) { return fract(sin(n * 91.345) * 47453.53); }
static float h2(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float vn(float2 p) {
    float2 i = floor(p), f = fract(p); float2 w = f * f * (3.0 - 2.0 * f);
    return mix(mix(h2(i), h2(i + float2(1, 0)), w.x), mix(h2(i + float2(0, 1)), h2(i + float2(1, 1)), w.x), w.y);
}

static float3 skyAt(float tod, float y) {
    // Key colours over the day (top, horizon).
    float3 nightT = float3(0.02, 0.03, 0.10), nightH = float3(0.08, 0.08, 0.20);
    float3 dawnT  = float3(0.25, 0.30, 0.55), dawnH  = float3(1.00, 0.62, 0.45);
    float3 dayT   = float3(0.25, 0.55, 0.95), dayH   = float3(0.70, 0.86, 1.00);
    float3 duskT  = float3(0.20, 0.15, 0.40), duskH  = float3(1.00, 0.45, 0.25);
    float3 top, hor;
    if (tod < 0.20)      { top = nightT; hor = nightH; }
    else if (tod < 0.28) { float k = (tod - 0.20) / 0.08; top = mix(nightT, dawnT, k); hor = mix(nightH, dawnH, k); }
    else if (tod < 0.36) { float k = (tod - 0.28) / 0.08; top = mix(dawnT, dayT, k);   hor = mix(dawnH, dayH, k); }
    else if (tod < 0.70) { top = dayT; hor = dayH; }
    else if (tod < 0.78) { float k = (tod - 0.70) / 0.08; top = mix(dayT, duskT, k);   hor = mix(dayH, duskH, k); }
    else if (tod < 0.86) { float k = (tod - 0.78) / 0.08; top = mix(duskT, nightT, k); hor = mix(duskH, nightH, k); }
    else                 { top = nightT; hor = nightH; }
    return mix(top, hor, pow(y, 1.6));
}

float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    float pix = param(u, 0), shift = param(u, 1), traffic = param(u, 2);
    float2 res = u.resolution;
    // Pixelate: snap to a coarse grid for the retro look.
    float2 grid = floor(res / pix);
    float2 q = (floor(uv * grid) + 0.5) / grid;
    float aspect = res.x / max(res.y, 1.0);
    float tod = fract(u.env.x + shift / 24.0);
    float night = 1.0 - smoothstep(0.22, 0.30, tod) + smoothstep(0.76, 0.84, tod);
    night = saturate(night);

    float3 col = skyAt(tod, q.y);

    // Sun / moon on an arc.
    float sunA = (tod - 0.25) * 6.2831;
    float2 sun = float2(0.5 + 0.42 * cos(sunA - 1.5708 + 3.1416), 0.80 - 0.62 * sin(sunA));
    float2 moon = float2(0.5 + 0.42 * cos(sunA + 1.5708), 0.80 + 0.62 * sin(sunA));
    float2 d = (q - sun) * float2(aspect, 1.0);
    col = mix(col, float3(1.0, 0.92, 0.6), smoothstep(0.045, 0.040, length(d)) * (1.0 - night));
    float2 dm = (q - moon) * float2(aspect, 1.0);
    float moonDisc = smoothstep(0.035, 0.031, length(dm)) * (1.0 - smoothstep(0.030, 0.026, length(dm - float2(0.012, -0.006))));
    col = mix(col, float3(0.95, 0.95, 0.85), moonDisc * night);

    // Stars.
    float2 sg = floor(q * float2(aspect, 1.0) * 160.0);
    float star = step(0.996, h2(sg)) * (0.6 + 0.4 * sin(u.time * 2.0 + h2(sg + 1.0) * 30.0));
    col += float3(star) * night * step(q.y, 0.65);

    // Drifting puffy clouds (fade out at night).
    float2 cp = float2(q.x * aspect * 5.0 + u.time * 0.02, q.y * 12.0);
    float cn = vn(cp) * 0.65 + vn(cp * 2.3) * 0.35;
    float cloud = smoothstep(0.62, 0.66, cn) * smoothstep(0.55, 0.15, q.y);
    float3 cloudCol = mix(float3(1.0), float3(1.0, 0.72, 0.62), smoothstep(0.70, 0.78, tod) + (1.0 - smoothstep(0.26, 0.34, tod)));
    col = mix(col, cloudCol, cloud * 0.85 * (1.0 - night * 0.85));

    // Three skyline layers, back to front.
    for (int layer = 0; layer < 3; layer++) {
        float fl = float(layer);
        float width = 0.03 + 0.02 * (2.0 - fl);
        float x = q.x * aspect / width;
        float b = floor(x);
        float hgt = 0.18 + 0.30 * h1(b + fl * 31.0) + 0.06 * fl;
        float top = 1.0 - hgt - 0.10 + fl * 0.05;            // y of the roof (0 = top of screen)
        if (q.y > top && q.y < 0.92) {
            // Day: distant layers are hazier (lighter, bluer); each building gets its own tint.
            float tint = h1(b * 3.7 + fl * 11.0);
            float3 dayCol = mix(float3(0.45, 0.47, 0.55), float3(0.62, 0.56, 0.50), tint);
            dayCol = mix(dayCol * (0.75 - 0.12 * fl), skyAt(tod, 0.85), 0.35 - 0.15 * fl);
            float3 nightCol = float3(0.05, 0.055, 0.09) * (1.0 + 0.4 * fl);
            float3 bcol = mix(nightCol, dayCol, 1.0 - night);
            if (q.y < top + 1.5 * pix / res.y) bcol *= 1.25;          // lit roof edge
            // Windows.
            float2 w = float2(fract(x) * 6.0, (q.y - top) * res.y / pix / 2.5);
            float2 wid = float2(b * 7.0 + floor(w.x), floor(w.y));
            bool isWin = fract(w.x) > 0.35 && fract(w.y) > 0.4 && w.x > 0.6 && w.x < 5.4;
            float lit = step(0.45 + 0.35 * (1.0 - night), h2(wid + fl + floor(u.time / 40.0 + h2(wid) * 3.0)));
            if (isWin) {
                float3 dayWin = mix(bcol * 0.75, skyAt(tod, 0.3) * 0.9, 0.35);   // glass reflects the sky
                float3 nightWin = mix(bcol * 0.8, float3(1.0, 0.85, 0.45), lit);
                bcol = mix(nightWin, dayWin, 1.0 - night);
            }
            col = bcol;
        }
    }

    // Street with car lights.
    if (q.y >= 0.92) {
        col = mix(float3(0.06, 0.06, 0.08), float3(0.30, 0.30, 0.33), 1.0 - night);
        for (int i = 0; i < 6; i++) {
            float fi = float(i);
            if (fi >= traffic * 3.0) break;
            float dir = fi < 3.0 ? 1.0 : -1.0;
            float lane = dir > 0.0 ? 0.95 : 0.975;
            float cxp = fract(h1(fi) + dir * u.time * (0.03 + 0.02 * h1(fi + 7.0)));
            float2 cp = float2(cxp, lane);
            float2 dd = (q - cp) * float2(aspect, 1.0);
            float car = step(abs(dd.x), 0.012) * step(abs(dd.y), 0.006);
            float3 light = dir > 0.0 ? float3(1.0, 0.95, 0.7) : float3(1.0, 0.2, 0.15);
            col = mix(col, light, car * mix(0.6, 1.0, night));
        }
    }

    // Fireworks at clicks.
    for (int i = 0; i < u.clickCount; i++) {
        float age = u.time - u.clicks[i].z;
        if (age < 0.0 || age > 2.5) continue;
        float2 c = u.clicks[i].xy;
        float2 r = (q - c) * float2(aspect, 1.0);
        float dist = length(r), ang = atan2(r.y, r.x);
        float spoke = step(0.75, fract(ang / 6.2831 * 18.0 + h2(c) * 3.0));
        float ring = smoothstep(0.012, 0.0, abs(dist - age * 0.09)) * spoke;
        float3 fc = 0.5 + 0.5 * cos(6.2831 * (h2(c) + float3(0.0, 0.33, 0.67)));
        col += fc * ring * (1.0 - age / 2.5) * 1.5;
    }
    return float4(saturate(col), 1.0);
}
