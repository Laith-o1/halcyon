# Halcyon: project plan (living memory)

> Open-source, battery-first live wallpaper engine for macOS (Apple Silicon).
> Interactive 2D/3D wallpapers, shaders, video and web; a plugin format so we can keep adding wallpapers; lock-screen support.
> **This file is the source of truth for what we're building. Update it as decisions change.**

Status: **Koi pond done; lock screen works (Aerial route, user-confirmed); shader/scene/video/web runtimes done** (created 2026-11-27)

---

## 1. Goals

1. **Many wallpapers, one engine.** The koi pond ([example.md](example.md)) is only the first. Adding a new wallpaper must not require touching the engine.
2. **Interactive.** Wallpapers react to clicks, cursor movement, time of day, and optionally audio, battery, or weather.
3. **3D capable.** Real-time 3D scenes as well as 2D sprites and shaders.
4. **Battery first.** On an idle desktop it should use close to zero energy, and it should never get in the way of the apps running on top of it.
5. **Lock screen.** The current wallpaper also shows on the lock screen (see §6, the hardest part).
6. **Native Mac app.** Menu-bar app plus a settings/gallery window; multi-display support; per-display and per-Space choice.

Non-goals (for now): Windows/Linux, a Steam Workshop client, and a marketplace.

---

## 2. Existing engines we studied (Nov 2026)

What we'll borrow from each:

| Project | Why it matters to us | Borrow |
|---|---|---|
| [Plash](https://github.com/sindresorhus/Plash) (~4k★, MIT) | Most mature open-source Mac wallpaper app; web pages as wallpapers | Desktop window level setup, browsing mode, "deactivate on battery" UX, multi-display |
| [OpenWallpaperMac](https://github.com/MozeeB/OpenWallpaperMac) (MIT) | Video, web, Metal shader and Wallpaper Engine (WE) import in one app | **Pause-rule system**: fullscreen, battery, Low Power Mode, overheating |
| [ooid](https://github.com/magicsk/ooid) (GPL-3) | 22 interactive Metal shader wallpapers that also work as a screensaver | Shader host plus mouse uniforms; `.saver` bundle packaging |
| [Palle](https://github.com/mythreyen/palle) (MIT) | Real-time 3D in Metal with mouse parallax; frame rate steps down on battery | Adaptive fps ladder |
| [ShaderDesk](https://github.com/ilrein/shaderdesk) (MIT) | One `.metal` file = one wallpaper, compiled at runtime | **Plugin idea**: drop in a file, no rebuild |
| [Keksuccino LiveWallpaper](https://github.com/Keksuccino/LiveWallpaper) | Rust+Metal renderer; claims **lock screen** support | Its lock-screen mechanism (main RE target, §6) |
| [open-wallpaper-engine-mac](https://github.com/deepratna-awale/open-wallpaper-engine-mac) (GPL-3, beta) | Plays Wallpaper Engine scenes on Mac | Possibly WE `scene.pkg` import later |
| [Wallnetic](https://github.com/fatihkan/wallnetic) (MIT) | Polished SwiftUI + Metal video wallpaper app | Video path, Liquid Glass UI patterns |

License note: we can copy code only from MIT projects (with attribution). GPL projects (ooid, open-wallpaper-engine-mac) are for **ideas only**, unless we decide to make Halcyon GPL too. **Decision: Halcyon is MIT**, so we clean-room anything GPL.

---

## 3. Language and stack decision

**Swift 6 + AppKit/SwiftUI + Metal** (SpriteKit/SceneKit/RealityKit where they help).

Why:
- The desktop window level, display/Space/fullscreen notifications, power state (`ProcessInfo.isLowPowerModeEnabled`, IOKit power sources, thermal state), occlusion (`NSWindow.occlusionState`) and screensaver/lock-screen hooks are all native AppKit/IOKit APIs. Swift reaches them with no bridging layer.
- Metal is the most power-efficient way to draw on Apple Silicon. Calling it directly from Swift gives us full control over frame pacing (`CAMetalDisplayLink` / `MTKView` with `preferredFramesPerSecond`, and drawing only when something changed).
- Toolchain already installed: Xcode 26.1, Swift 6.2.1, macOS 26.6, arm64.

Alternatives we rejected:
- **Rust + Metal (wgpu/metal-rs):** good renderer, but every macOS API needs Objective-C bridging, and it's slower to build UI with. Rust-based Keksuccino proves it can work, but Swift is less friction for a Mac-only app.
- **Electron/Tauri + WebGL:** a browser engine running all the time means worse battery use. We still support **web wallpapers** as one plugin type, through a single shared `WKWebView`.
- **Unity/Godot:** heavy runtimes, poor power control, and awkward to put behind desktop icons.

---

## 4. Architecture

```
Halcyon.app (menu bar, LSUIElement)
├── Core
│   ├── DisplayManager       one wallpaper window per NSScreen (desktop level, ignores mouse, all Spaces)
│   ├── PowerGovernor        battery/LPM/thermal/occlusion/fullscreen/lock/sleep → target fps (0…60)
│   ├── InputBridge          global mouse monitor → desktop-local events (click, move, scroll), only on empty desktop
│   ├── EnvironmentFeed      time of day, sun position, battery %, optional weather/audio level
│   └── WallpaperRegistry    discovers wallpaper packs, validates manifests, hot-reloads in dev
├── Runtimes (one per wallpaper type, all implement WallpaperRuntime protocol)
│   ├── ShaderRuntime        single/multipass .metal fragment shaders + uniforms (time, mouse, clicks[], resolution)
│   ├── SceneRuntime         native Swift scenes (SpriteKit / Metal / RealityKit) shipped as code: koi pond lives here
│   ├── VideoRuntime         AVPlayerLayer, HEVC hardware decode, seamless loop
│   └── WebRuntime           single WKWebView, injected `halcyon` JS bridge for input + fps cap
├── LockScreen
│   ├── Snapshotter          renders the current wallpaper to a still image / looping HEVC
│   └── Installer            pushes it to the lock screen (see §6)
├── ScreenSaver target       .saver bundle reusing the same runtimes
└── UI (SwiftUI)             gallery, per-display picker, per-wallpaper settings, power rules
```

### Plugin / wallpaper pack format (`*.halcyon` folder)

```
koi-pond.halcyon/
├── manifest.json     id, name, version, author, type (shader|scene|video|web), entry,
│                     interactive: [click, hover], supports3D, defaultFps, settings schema, lockScreen: {mode}
├── preview.heic      gallery thumbnail
├── entry             main.metal | scene bundle id | loop.mov | index.html
└── assets/           sprites, textures, sounds
```

- Shader, video and web packs are **data only**. Users can drop them into `~/Library/Application Support/Halcyon/Wallpapers/`.
- Scene packs are native code built into the app (or loadable bundles later). Built-in wallpapers like the koi pond go here.
- Each pack declares a **settings schema** (sliders, colors, toggles), and the UI generates the settings screen from it automatically. Example: koi count, water color, ripple strength.

### WallpaperRuntime protocol (draft)

```swift
protocol WallpaperRuntime: AnyObject {
    init(pack: WallpaperPack, layer: CAMetalLayer, settings: Settings) throws
    func handle(_ event: DesktopInputEvent)       // click / move / scroll in wallpaper coords
    func update(environment: EnvironmentSnapshot)
    func setFrameBudget(_ fps: Int)               // 0 = paused, PowerGovernor decides
    func renderStill(size: CGSize) -> CGImage      // for lock screen + previews
    func renderLoop(seconds: Double, to url: URL) async throws  // HEVC for lock screen aerial
}
```

---

## 5. Battery strategy (PowerGovernor rules)

| State | fps |
|---|---|
| Desktop fully covered (`occlusionState` ≠ visible) / fullscreen app / screen locked / display asleep | **0, and the GPU stops working** |
| On battery or Low Power Mode | user choice: pause / freeze on the last frame / 15 fps |
| Thermal state `.serious`+ | 15 → 0 |
| Idle desktop, plugged in | 30 (manifest default) |
| Recent interaction (≤ 2 s) | up to 60 (ProMotion-aware) |

Plus: skip frames when nothing on screen changes, render at reduced resolution and let the GPU upscale it, never run a CPU-heavy simulation every frame (koi steering runs at 15 Hz with interpolation in between), and use one shared Metal device/queue for all displays.

Measure with: `sudo powermetrics --samplers gpu_power,cpu_power`, the Energy Impact column in Activity Monitor, and the Instruments Energy template. **Target: Energy Impact < 1 when the wallpaper is visible and idle at 30 fps; 0 when it's covered.**

---

## 6. Lock screen (research + reverse engineering)

macOS has **no public API** for showing a live wallpaper on the lock screen. Known routes, to verify:

1. **Static:** setting the desktop picture with `NSWorkspace.setDesktopImageURL` also changes the lock screen on macOS 14+. We'd use the `renderStill()` snapshot. Easy and reliable; this is our MVP.
2. **Custom aerial (animated):** since Sonoma, the moving lock-screen wallpaper comes from Apple's Aerial system (`idleassetsd`, assets in `/Library/Application Support/com.apple.idleassetsd/Customer/`, catalogue `entries.json`). Third-party apps reportedly add or replace an aerial with their own HEVC loop. We'd `renderLoop()` → HEVC → register it as an aerial. It **can't be interactive**, but it can move.
3. **Screensaver:** a `.saver` bundle so the same wallpaper runs as the screen saver before locking.

**Reverse-engineering targets (RE MCP):**
- `idleassetsd`, `WallpaperAgent`, and the private `WallpaperKit`/`Wallpaper*.framework`: find how aerial assets are registered and refreshed, what the `entries.json` schema is, whether a code signature or SIP blocks changes, and how to force a refresh without logging out.
- Keksuccino LiveWallpaper's lock-screen code: it's open source, so read the code first, and analyze the binary only if the source is incomplete.
- How commercial apps (Wallper, Backdrop) do lock-screen video: **observe behavior only, for interoperability.** We don't copy their code or assets.

Rules for RE work: only for interoperability with macOS; no bypassing SIP or DRM; findings are written down in `docs/re-notes/` and we implement clean-room from those notes.

**First RE pass done (2026-11-27). See [docs/re-notes/01-lock-screen-aerials.md](docs/re-notes/01-lock-screen-aerials.md).** Key results:
- A third-party `com.apple.wallpaper` extension is **impossible** (it needs the private entitlement `com.apple.private.wallpaper.extension`).
- The Aerial catalog and videos live in the **user-writable** `~/Library/Application Support/com.apple.wallpaper/aerials/{manifest/entries.json, videos/<UUID>.mov}`, so no admin rights are needed.
- Apple's format is HEVC `hvc1`, 4K, 10-bit Rec.709, 240 fps nominal, no audio.
- Candidate routes: swap the video of a selected Aerial / add our own entry to `entries.json` (re-applied after each manifest refresh) / the `AerialManifestURLOverride` pref (to be decompiled).

---

## 7. Roadmap & progress checklist

- **Phase 0: Plan** ✅ this file, example.md, git repo.
- **Phase 1: Engine skeleton** ✅ (2026-11-27)
  - [x] SwiftPM package: `HalcyonCore` library + `Halcyon` menu-bar app + tests (`swift build`, `swift test`)
  - [x] Pack format: `manifest.json` (+ validation, settings schema), `WallpaperRegistry` (built-ins + `~/Library/Application Support/Halcyon/Wallpapers` + `--packs <dir>`)
  - [x] `WallpaperRuntime` protocol + `RuntimeFactory` (scenes register themselves; engine stays wallpaper-agnostic)
  - [x] `DesktopWindow`: desktop level, all Spaces, click-through, one per display, rebuilt on display changes
  - [x] `PowerPolicy` (pure, unit-tested) + `PowerMonitor` (battery, Low Power Mode, thermal, lock, display sleep; event-driven) + per-window occlusion
  - [x] `InputBridge`: global click/hover only over empty desktop (window bounds + layers; no Accessibility, no keystrokes)
  - [x] `ShaderRuntime`: single-function `.metal` packs compiled at runtime; uniforms: time, resolution, mouse, 8 clicks, 16 params
  - [x] Demo pack `Wallpapers/calm-water.halcyon` (caustics + click ripples)
  - [x] Menu: wallpaper picker, auto-generated settings sliders, Pause, On-Battery mode, status line, open/reload packs folder
  - [x] Offscreen `renderStill()` (previews, lock-screen still, visual tests)
  - [x] Verified: renders at desktop level; covered/battery → 0 fps, ~0.2% CPU (`HALCYON_DEBUG=1` logs decisions)
  - [ ] Energy measurement while visible (powermetrics / Activity Monitor), needs an uncovered desktop
- **Phase 2: Koi Pond (SceneRuntime)** ✅ (2026-11-27)
  - [x] `HalcyonScenes` module; scenes self-register (`KoiPondRuntime.register`) so the engine stays agnostic
  - [x] Softer, wavier caustic water + slow wave bands + click ripple rings (Calm Water softened too)
  - [x] Original pixel-art koi drawn procedurally in the shader (6 varieties: kohaku, showa, ogon, chagoi, tancho, yellow/black); no bitmap assets
  - [x] Body bend into turns + tail swing, translucent fins, eyes, outline pixels, premultiplied soft shadows
  - [x] Steering: wander, separation, edge avoidance, staggered attract-to-ripple → orbit → scatter (unit-tested)
  - [x] Lily pads with notches, veins, pink flowers; gentle drift; pads cast shadows
  - [x] Settings: koi count, swim speed, water speed, ripple strength, lily pads, pixel size
  - [x] `--snapshot` dev mode + render test; README images rendered by the engine itself
  - [ ] Watch it live on an uncovered desktop and tune the feel (speeds, ripple size)
  - [x] Extras: floating cherry petals (drift, spin, pushed outward by ripple fronts) and a paddling turtle with a plated shell; settings `Petals` (0–24) and `Turtle` toggle; draw lists over 4 KB use a triple-buffered MTLBuffer ring (tested)
  - [x] Energy measurement (`scripts/bench.sh`, `--bench N` forces visible rendering). M-series, 30 fps unless noted, idle GPU baseline 3%:

    | Wallpaper | CPU (1 core) | GPU before (2 px/pt) | GPU after |
    |---|---|---|---|
    | Calm Water | 2.3% | ~30% | **~9%** (0.75 px/pt, 24 fps) |
    | Koi Pond | 2.7% | ~30% | **~10%** (1 px/pt + 15 Hz water cache) |
    | Galaxy | 2.7% | ~13% | **~9%** |
    | Fireflies (web) | 0.7%* | n/a | ~3%* |

    \*the web page runs in WebKit's own process (not counted) and may be throttled while covered; measure on a visible desktop.
    All of these drop to **0** when covered, locked, asleep or (by default) on battery.
  - [x] Koi water cached in a texture, refreshed at 15 Hz (every frame while a ripple animates); fish composited every frame: GPU ~14% → **~10%**, looks identical (live capture)
- **Phase 3: Lock screen** ⏳ (user approved 2026-11-27)
  - [x] `renderFrame(size:time:dt:)` on every runtime + deterministic `sceneSeed`
  - [x] `LoopExporter`: any wallpaper → seamless HEVC loop (A/B crossfade with two identically-seeded runtimes, O(1) memory). 4K/30 s koi loop: 45 s to render, ~50 MB
  - [x] `LockScreenAerial`: status / install / restore in the *user* Aerial store, original moved to `~/Library/Application Support/Halcyon/Backups/aerials` (unit-tested, byte-exact restore)
  - [x] CLI: `--export-loop`, `--lockscreen status|install|restore`
  - [x] Installed koi loop as "Tahoe Day" (original sha256 prefix `2cdb8d04ca6a7d3d` backed up)
  - [x] **Confirmed by user (2026-11-27): the lock screen plays the Halcyon koi loop** after selecting Tahoe Day in System Settings
  - [x] Guard: install record + private loop copy; at launch and on any change in the Aerial videos folder, a replaced loop is re-applied. A complete new Apple file becomes the backup; a partial/unplayable one never overwrites a good backup (tested). Existing install re-registered (backup sha unchanged)
  - [ ] Confirm after the next restart that the lock screen still shows the koi loop
  - [x] Menu › Lock Screen: status, “Use <wallpaper> on Lock Screen…” (confirm → child-process export with live % → install → offer to open Wallpaper Settings; video packs install directly), “Restore Apple Aerial”, “Open Wallpaper Settings”
  - [ ] User to try the menu flow end-to-end (menus can't be clicked from the CLI session)
  - [x] Route 3: **Halcyon.saver** (`scripts/make-saver.sh`): ScreenSaverView hosting any shader/scene pack, Options sheet to choose it (ScreenSaverDefaults), automatic gentle ripples every 5–9 s, 1 px/pt rendering, driven by animateOneFrame at 30 fps. Verified by loading the bundle like the screen-saver host (principal class, Koi Pond renders). Not installed: double-click to install
  - [ ] Route 1 (static still as desktop picture): not needed while the Aerial route works
- **Phase 4: More runtimes and wallpapers** ⏳
  - [x] `setFrameBudget(_:)` hook so non-Metal runtimes obey the governor
  - [x] `VideoRuntime`: muted AVPlayerLooper, aspect-fill, never blocks display sleep, stops at 0 fps, still via AVAssetImageGenerator (tested with a generated clip, no binary fixtures)
  - [x] `WebRuntime`: WKWebView pack, JS bridge (`halcyon:click/move/settings` events, `halcyon.fps/paused/settings`), rAF throttled + parked at 0 fps, media suspended, non-persistent storage, network blocked (content rule list, tested), navigation limited to the pack folder
  - [x] Example web pack `Wallpapers/fireflies.halcyon` (canvas, swarms to clicks)
  - [x] Real 3D scene: **Galaxy** (built-in): 16k stars in a static GPU buffer, perspective camera orbiting + cursor parallax, density-wave spiral rotation in the vertex shader, click → ray/plane hit → shockwave through the disc; additive point sprites, ~100 B uniforms per frame (tested)
  - [x] Gallery window (SwiftUI, ⌘G / `--gallery`): grid with engine-rendered previews (cached per version / entry mtime, rendered one per run-loop turn, web last), type badges, click to apply, context menu (Show in Finder, Move to Trash for imported packs)
  - [x] Pack import: drop `.halcyon` folders on the gallery → validated, copied to the user folder by id (scene packs refused), tested
  - [x] Fixed: WebKit rejected the network-block regex (no `|` support), so web packs weren't actually network-blocked; now one rule per scheme, load refused if rules fail, compile test added
- **Phase 5: Polish** ⏳
  - [x] `scripts/make-app.sh` → `build/Halcyon.app` (release, `LSUIElement`, bundle id `app.halcyon.Halcyon`, ad-hoc signed with hardened runtime, 928 KB); bundled packs load from `Contents/Resources/Wallpapers`
  - [x] Start at Login (SMAppService; enabled only when running from the .app)
  - [x] App icon: drawn procedurally (`scripts/make-icon.swift`, generated by make-app; only a 512 px PNG preview is committed)
  - [x] Per-display wallpaper (Menu › Displays, shown with 2+ displays): overrides keyed by display UUID, persisted, pruned when a pack disappears; per-window fps/settings/hover follow each display's pack (tested logic; multi-display UI untested, user has 1 display)
  - [ ] Per-Space wallpaper (needs private CGS Space APIs; deferred)
  - [x] Distribution **without a Developer ID**: `scripts/install.sh` builds on the user's Mac (no quarantine flag → no Gatekeeper prompt, verified); `scripts/make-dmg.sh` makes an ad-hoc DMG with "Open Anyway" instructions; `scripts/uninstall.sh` (restores the Aerial)
  - [ ] Developer ID + notarization: optional later, only removes the DMG's first-launch step
  - [x] Updates without Sparkle/keys: `UpdateChecker` compares the GitHub latest release with the bundle version (weekly + menu item), points to the installer/release page (tested)
  - [x] First launch opens the Gallery; About item shows the version
  - [x] GitHub Actions: CI (build + test + app/saver) and Release (tag `vX.Y.Z` → tests → DMG + sha256 → GitHub Release). Needs the `workflow` token scope to push
  - [x] Pack-author docs (`docs/packs.md`)
  - [x] `renderScale` manifest key (default 1 px/pt): ~2–3x less GPU with no visible change for soft scenes

- **Phase 6: More wallpapers & hardening** ⏳ (2026-11-28)
  - [x] New shader packs: **Rain on Glass** (lens drops over bokeh city, click wipes the fog), **Lava Lamp** (metaballs, click adds heat, 0.5 px/pt), **Terminal Rain** (procedural 5×7 glyph columns, click pulse)
  - [x] `--gpu-bench [frames]`: exact GPU ms/frame per pack from Metal timestamps at real drawable size (system-wide ioreg sampling proved unreliable: baseline jumped to 27% from other apps)
  - [x] **Fixed use-after-free** in `OffscreenRenderer` (CGContext was given a temporary `&array` pointer): crashed release builds in snapshot/preview/export paths; CoreGraphics now owns the buffer. Full suite also passes with `swift test -c release`

    | Pack | GPU ms/frame | at fps | GPU busy |
    |---|---|---|---|
    | calm-water | 1.03 | 24 | 2.5% |
    | galaxy | 0.50 | 30 | 1.5% |
    | koi-pond | 1.25 (no water cache in this path) | 30 | 3.7% |
    | lava-lamp | 0.22 | 24 | 0.5% |
    | rain-glass | 1.96 | 24 | 4.7% |
    | terminal-rain | 0.11 | 20 | 0.2% |

  - [x] Shader contract: `u.env` (x = local time of day 0…1, y = day of year); `--tod` override for stills
  - [x] **Pixel City** shader pack: skyline follows the real time of day (dawn/day/dusk/night, sun & moon arcs, stars, puffy clouds, lit windows at night, sky-reflecting glass by day), traffic lights on the street, click = firework; 15 fps

  - [x] **Aquarium (3D)** built-in scene: generated low-poly fish mesh (loft + fins), instanced with per-species colour/pattern, swim wave in the vertex shader, depth buffer, lighting + distance fog; sand floor with caustics and round pebbles, light shafts, rooted swaying kelp, bubble streams; click drops food (ray → plane), fish chase and eat it; cursor parallax. 0.91 ms/frame (2.7% GPU busy). Also in the screen saver
  - [x] Offscreen renderer supports a depth buffer; AVFoundation calls moved to async `load` (release build has 0 warnings)

- **Phase 7: Koi Pond matches the reference reel** ✅ (2026-11-28, after user feedback)
  - [x] Re-studied the reel frame by frame (6–34 s): a thin white ring appears, **every** fish joins an evenly spaced circle and **keeps swimming around it** (they never stop), then drifts away; water has snaking dark bands; a pufferfish wanders. The user confirmed the fish react to **music playing on the Mac**
  - [x] Gather rewritten: slots assigned in angular order (no crossing), the whole circle rotates continuously; fish chase a point just ahead of their slot; dispersal afterwards (tested: on-ring, even spacing, still moving)
  - [x] Ring is a sprite (thin soft white line + glow, fades in/out, pulses on beats), drawn every frame over the 15 Hz water cache
  - [x] Bigger koi (as in the reel), larger circle, thin wavy shadow bands, pufferfish (joins the circle), turtle now optional
  - [x] **Music reaction**: `AudioMonitor` taps system output via Core Audio process taps (macOS 14.2+, "System Audio Recording" permission, `NSAudioCaptureUsageDescription`), RMS → adaptive loudness + beat detection (`BeatDetector`, tested). Only loudness/beats leave the tap; nothing recorded. Runs **only while an "audio" wallpaper is drawing** (stops at 0 fps)
  - [x] ~1 s of music → sustained circle (centre, or last click); louder = faster orbit; beats = ring pulse + tail flick + speed burst; 3 s of silence → dissolve. Settings: Dance to music, Circle size, Pufferfish. Menu: React to Music
  - [x] Shader packs get `u.env.z` (music level) / `u.env.w` (beat pulse); web packs get `halcyon:audio` events
  - [ ] User check: live with real music (`Halcyon --audio-probe 8` prints what the tap hears)

Wallpaper ideas backlog: koi pond 🐟, rain on glass, aquarium (3D), starfield/galaxy, lava lamp metaballs, pixel city day and night, terminal/ASCII rain, particle field that follows the cursor, real-time weather sky.

---

## 8. Open questions

- Minimum macOS: 14 (Sonoma) or 15? We're on 26; Liquid Glass UI needs 26. → Lean toward **macOS 14+** for the engine, with Liquid Glass used only where it's available.
- Do we ever support loading native scene packs as plugins (code signing, sandboxing), or do native scenes stay built-in only?
- Mac App Store (sandboxed: limits the lock-screen route 2) or direct download only? → Probably **direct download (DMG)**.
