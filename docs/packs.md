# Making Halcyon wallpaper packs

A pack is a folder named `<anything>.halcyon` with a `manifest.json` and an entry file.
Drop it on the Gallery window (or into `~/Library/Application Support/Halcyon/Wallpapers/`
and choose **Reload Wallpapers**).

## manifest.json

| Key | Required | Meaning |
|---|---|---|
| `id` | yes | lowercase letters, digits, `.` `-` (unique; the import folder is named after it) |
| `name` | yes | shown in the menu and gallery |
| `type` | yes | `shader`, `video` or `web` (`scene` = compiled into the app, not importable) |
| `entry` | yes | relative path inside the pack (`water.metal`, `loop.mov`, `index.html`) |
| `version`, `author` | no | bump `version` to refresh the cached gallery preview |
| `interactive` | no | any of `"click"`, `"hover"`, `"audio"` (music level + beats; the system-audio tap runs only while such a wallpaper is visible) |
| `defaultFps` | no | frame rate on an idle, plugged-in desktop (1–120, default 30) |
| `renderScale` | no | drawable pixels per point, 0.5–2 (default 1). Soft content looks the same at 0.75–1 and costs far less GPU than 2 |
| `settings` | no | sliders/toggles shown in the menu: `{ "key", "label", "kind": "slider"|"toggle", "default", "min", "max" }` |

The engine decides the real frame rate: **0 whenever the desktop is hidden, locked or asleep**, the
user's battery choice on battery / Low Power Mode, reduced when the Mac is hot, and up to 60 for
2 seconds after a click.

## Shader packs

One Metal function, compiled at runtime:

```metal
float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    // uv: 0…1, (0,0) top-left
    // u.time, u.resolution (pixels), u.mouse (0…1), u.clicks[i] = (x, y, clickTime, 0), u.clickCount
    // param(u, i): settings values in manifest order (up to 16)
    // u.env.x: local time of day 0…1 (0.5 = noon), u.env.y: day of year 0…1
    // u.env.z: music loudness 0…1, u.env.w: beat pulse (1 on a beat, fades). Add "audio" to interactive.
    return float4(uv, 0.5 + 0.5 * sin(u.time), 1);
}
```

Tips: every pixel runs this every frame, so keep loops small. A click is "fresh" while `u.time - u.clicks[i].z` is small.

## Video packs

Muted, looping, aspect-fill. Use HEVC (`hvc1`) so the media engine decodes it in hardware.
Video never keeps the display awake and stops completely at 0 fps.

## Web packs

`index.html` runs in a sandboxed WKWebView: **no network**, no persistent storage, only files
inside the pack can load.

```js
halcyon.fps; halcyon.paused; halcyon.settings          // read-only state
addEventListener('halcyon:click',    e => e.detail.x /* 0…1 */);
addEventListener('halcyon:move',     e => e.detail.y);   // only with "hover"
addEventListener('halcyon:settings', e => apply(e.detail));
addEventListener('halcyon:audio',    e => e.detail.level /* 0…1 */ && e.detail.beat);  // with "audio"
```

`requestAnimationFrame` is throttled to `halcyon.fps` and parked at 0, so also draw once on
`resize` (previews and paused states use that frame). Store positions as fractions of the screen.

## Measuring cost

```sh
.build/release/Halcyon --packs "$PWD/Wallpapers" --gpu-bench 40   # exact GPU ms/frame per pack (preferred)
scripts/bench.sh 15     # live CPU % + system GPU utilization (noisy if other apps use the GPU)
```

Aim for under ~2 ms/frame at your pack's `renderScale` on an M-series Mac.
