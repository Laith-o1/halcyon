# Reference example: Koi Pond wallpaper

**Source:** Instagram reel by @karimeltalawii (Karim Ezzat), 26 Nov 2026:
<https://www.instagram.com/reel/DgOFBPwSvqh/>
Caption: "احسن استخدام لـClaude Pt.3" ("Best use of Claude, Pt. 3"). This is a custom wallpaper someone built with Claude, not a product we can install.

Frames: `docs/example-frames/` (kept local only, gitignored: third-party content)


## What it does

| Aspect | Observed behavior |
|---|---|
| Scene | Top-down view of a pond: turquoise water with animated caustic light (the shimmering network of light lines) |
| Fish | About 10 pixel-art koi in various colors (kohaku, showa, ogon gold, chagoi brown, black/yellow); they swim in smooth curves, and their bodies bend as they swim |
| Props | Floating lily pads with pink flowers, a small pufferfish-like critter, small pebbles or bubbles |
| Interaction | A thin white **ring** appears; **every** koi joins an evenly spaced circle and keeps **swimming around it**, then they drift apart. It reacts to **music playing on the Mac** (user confirmed) |
| Depth | Soft shadows under the fish make the pond look 3D, but the scene is 2D |
| Desktop integration | Sits under the menu bar and Dock, like a normal wallpaper; every app keeps working on top of it |
| Display | MacBook Air built-in display, full screen |

## Our version (first wallpaper for Halcyon)

We build it with our own pixel art (we don't copy their assets):

- Water: fragment shader (caustics + gentle refraction). It costs almost nothing on the GPU.
- Koi: sprite sheets with bone/segment wiggle. Flocking-style steering: wander, separation, and "attract to ripple".
- Ripple: ring shader plus a displacement pulse, triggered by a global click on the empty desktop.
- Optional ideas: koi that react to cursor hover (they flee from a fast cursor), the time of day changes the lighting, rain on the pond when the weather is rainy.

## Battery targets

- Cap at 30 fps (60 only while the user interacts, for about 2 s after a click).
- 0 fps when the desktop is covered, a fullscreen app is active, the screen is locked, or the display is asleep.
- When on battery or in Low Power Mode, the user picks one of: pause, 15 fps, or freeze on the last frame.
