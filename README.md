<img src="docs/images/icon.png" width="96" align="right" alt="Halcyon icon">

# Halcyon

Open-source, battery-first live wallpaper engine for macOS (Apple Silicon, macOS 14+).
Interactive wallpapers drawn with Metal at desktop level, under your icons, with
strict power rules: **0 fps whenever the desktop is hidden, locked or asleep**, and
pause or slow down on battery.

> Status: early development. See [PLAN.md](PLAN.md) for the roadmap.

| Koi Pond (built-in scene) | Galaxy (built-in 3D scene) |
|---|---|
| ![Koi Pond](docs/images/koi-pond.jpg) | ![Galaxy](docs/images/galaxy.jpg) |
| **Aquarium** (built-in 3D scene) | |
| ![Aquarium](docs/images/aquarium.jpg) | |
| **Calm Water** (shader pack) | **Fireflies** (web pack) |
| ![Calm Water](docs/images/calm-water.jpg) | ![Fireflies](docs/images/fireflies.jpg) |
| **Rain on Glass** | **Lava Lamp** · **Terminal Rain** |
| ![Rain on Glass](docs/images/rain-glass.jpg) | ![Lava Lamp](docs/images/lava-lamp.jpg) ![Terminal Rain](docs/images/terminal-rain.jpg) |
| **Pixel City** (follows your time of day) | |
| ![Pixel City](docs/images/pixel-city.jpg) | |

Play music and the koi gather into a circle around a glowing ring and swim around it, faster when the music is louder, flicking on every beat. Clicking the desktop moves the ring (or starts a short circle without music).

## Install

**Recommended: build it on your Mac** (no Apple Developer ID needed, no security warnings):

```sh
curl -fsSL https://raw.githubusercontent.com/Laith-o1/halcyon/main/scripts/install.sh | sh
# add the screen saver too:  … | sh -s -- --with-saver
```

This needs Xcode or the Command Line Tools (the script offers to install them). Halcyon is
compiled locally and installed to `~/Applications`. macOS only quarantines *downloaded* apps,
so there's nothing to approve. Run the same command again to update.

**Or download the DMG** from [Releases](https://github.com/Laith-o1/halcyon/releases). It's ad-hoc
signed but not notarized, so on first launch: macOS 15+ → System Settings › Privacy & Security ›
**Open Anyway**; macOS 14 → right-click the app › **Open**; or run
`xattr -dr com.apple.quarantine /Applications/Halcyon.app`.

**Updates:** Halcyon checks GitHub Releases weekly (menu › Check for Updates…).
**Uninstall:** `scripts/uninstall.sh` removes the app and screen saver and restores the Apple
Aerial if Halcyon replaced it on the lock screen (`--keep-data` keeps your imported wallpapers).

## Run it from source

```sh
swift build
.build/debug/Halcyon --packs "$PWD/Wallpapers" --wallpaper koi-pond
# render a still without touching the desktop:
.build/debug/Halcyon --snapshot pond.png --wallpaper koi-pond --click 0.5,0.5,3
```

A drop icon appears in the menu bar: pick a wallpaper, tweak its settings, pause,
or choose what happens on battery. `HALCYON_DEBUG=1` logs every frame-rate decision.

## Make a wallpaper

A wallpaper is a folder named `something.halcyon`:

```
my-wallpaper.halcyon/
├── manifest.json
└── shader.metal
```

```json
{ "id": "my-wallpaper", "name": "My Wallpaper", "type": "shader", "entry": "shader.metal",
  "interactive": ["click"], "defaultFps": 30,
  "settings": [{ "key": "speed", "label": "Speed", "kind": "slider", "default": 1, "min": 0, "max": 3 }] }
```

```metal
float4 wallpaper(float2 uv, constant HalcyonUniforms& u) {
    float speed = param(u, 0);                 // settings, in manifest order
    float3 c = 0.5 + 0.5 * cos(u.time * speed + uv.xyx * 3.0 + float3(0, 2, 4));
    return float4(c, 1);
}
```

Full guide: [docs/packs.md](docs/packs.md). Uniforms: `time`, `resolution`, `mouse` (0…1, top-left origin), `clicks[8]` (xy, click time), `clickCount`, `env.x` (local time of day 0…1), and `param(u, i)`.
Drop the folder into `~/Library/Application Support/Halcyon/Wallpapers/` and choose **Reload Wallpapers**.

### Video wallpapers

```json
{ "id": "my-loop", "name": "My Loop", "type": "video", "entry": "loop.mov" }
```

Use HEVC (`hvc1`) for hardware decoding. Video is muted, never keeps the display awake,
and stops completely whenever the desktop is hidden (or on battery, by default).

### Web wallpapers

```json
{ "id": "my-page", "name": "My Page", "type": "web", "entry": "index.html", "interactive": ["click"] }
```

The page gets a `halcyon` object and window events:

```js
addEventListener('halcyon:click', e => console.log(e.detail.x, e.detail.y)); // 0…1, top-left origin
addEventListener('halcyon:settings', e => apply(e.detail));                  // manifest settings
```

`requestAnimationFrame` is capped at the power governor's fps and parked when the desktop is hidden,
so also draw on `resize`. Network access is blocked, storage isn't persisted, and only files inside the pack load.

## Screen saver

```sh
scripts/make-saver.sh            # builds build/Halcyon.saver
open build/Halcyon.saver         # macOS offers to install it; pick the wallpaper under Options…
```

## Music reaction

Wallpapers that list `"audio"` (Koi Pond does) react to whatever your Mac is playing. Halcyon reads
only the **loudness and beat** of the system output through a Core Audio tap (macOS 14.2+); nothing
is recorded or saved, and the tap runs only while such a wallpaper is visible. macOS asks once for
**System Audio Recording** permission. Toggle it in the menu (**React to Music**).

## Lock screen (works, experimental)

macOS only plays Apple Aerials on the lock screen, so Halcyon records your wallpaper to a
seamless HEVC loop and swaps it in as the video of an Aerial you already downloaded.
The original is backed up and can be restored at any time.

```sh
.build/debug/Halcyon --export-loop ~/koi.mov --wallpaper koi-pond --seconds 30
.build/debug/Halcyon --lockscreen status
.build/debug/Halcyon --lockscreen install ~/koi.mov      # then pick that Aerial in System Settings
.build/debug/Halcyon --lockscreen restore                # put Apple's video back
```

## License

MIT
