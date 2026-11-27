# RE notes 01: How macOS 26 shows Aerial wallpapers (lock screen route)

- Date: 2026-11-27
- Host: macOS 26.6.2, arm64
- Tools: REA (Hopper provider), plutil, codesign, AVFoundation probe
- Scope: interoperability only. We read Apple's binaries and data files; we didn't modify anything.

Legend: **[O]** = observed directly, **[I]** = inference, **[?]** = unknown / to test.

---

## 1. A third-party wallpaper extension is impossible (dead end)

- **[O]** macOS renders wallpapers through ExtensionKit appexes in `/System/Library/ExtensionKit/Extensions/Wallpaper*.appex` (Aerials, Image, Dynamic, Gradient, Sonoma, Sequoia, …). All of them use the extension point `com.apple.wallpaper`.
- **[O]** `/System/Library/ExtensionKit/ExtensionPoints/com.apple.wallpaper.appexpt` requires the extension to hold the entitlement `com.apple.private.wallpaper.extension`, and the host to hold `com.apple.private.wallpaper.extension-host`.
- **[I]** `com.apple.private.*` entitlements are restricted to Apple-signed code, so a Halcyon wallpaper extension can't load. It would only work with SIP or AMFI disabled, which we won't do.

## 2. Aerial pipeline (the viable route)

The Aerials extension is `WallpaperAerialsExtension.appex` (sha256 `26619b39…2d19`). Its core types are `AerialManager`, `AerialAssetManifestManager`, `AerialAssetLoader`, `AerialAssetSettings`, `ChoiceDownloadCoordinator` and `AerialActivityScheduler` (module `WallpaperAerialsCore`). REA evidence: `ev_90c7788c…`, `ev_f918b999…`.

### 2.1 Manifest (catalog)
- **[O]** Remote config URL: `https://configuration.apple.com/configurations/internetservices/aerials/resources-config-26-0.plist`. That file points to a resources `.tar` on `sylvan.apple.com`.
- **[O]** The defaults domain `com.apple.wallpaper.aerial` holds `remoteResourceURL`, `remoteResourceExpirationDate`, `scheduledUpdateDate`, `lastUpdateDate` and `LastAerialDownloadDate`. The manifest refreshes on a schedule (background activity `com.apple.wallpaper.aerials.background-activity`).
- **[O]** The binary contains the preference key strings **`AerialManifestURLOverride`** and `ShowFiveSecondAerialShuffleOption`. **[?]** Which domain they're read from, and whether a `file://` URL is accepted. Decompile the users of the `AerialManifestURLOverride` string to find out.
- **[O]** The tar unpacks to `entries.json` (assets and categories) plus `TVIdleScreenStrings.bundle` (localized names).

### 2.2 Storage locations
| Path | Owner | Contents |
|---|---|---|
| `~/Library/Application Support/com.apple.wallpaper/aerials/manifest/entries.json` | **user** | the catalog used by the extension **[O]** |
| `~/Library/Application Support/com.apple.wallpaper/aerials/manifest/manifest.source` | user | path of the tar it came from **[O]** |
| `~/Library/Application Support/com.apple.wallpaper/aerials/videos/<ASSET-UUID>.mov` | **user** | downloaded videos (xattrs: `LastETag`, quarantine) **[O]** |
| `~/Library/Application Support/com.apple.wallpaper/aerials/thumbnails/` | user | previews **[O]** |
| `/Library/Application Support/com.apple.idleassetsd/Customer/{entries.json,4KSDR240FPS/,…}` + `Aerial.sqlite` | root:admin 755 | system-wide copy used by idleassetsd (screensaver/login window) **[O]**. On this Mac its video folders are empty. |
| `~/Library/Application Support/com.apple.wallpaper/Store/Index.plist` | user | the current wallpaper choice per display/Space: `Provider` + opaque `Configuration` data + `Files` **[O]** |

**[I]** The extension's sandbox exceptions (read-write access to `/Library/Application Support/com.apple.idleassetsd/` and `~/Library/Application Support/com.apple.wallpaper/`) suggest that **the lock screen and desktop Aerials read videos from the user store**, which **Halcyon can write to without admin rights**. **[?]** Whether the lock screen (loginwindow) reads the user store or the idleassetsd copy. Test this.

### 2.3 Entry schema (`entries.json` → `assets[]`)
```json
{ "id": "UUID", "shotID": "TA_L_002", "localizedNameKey": "…", "accessibilityLabel": "Tahoe Day",
  "categories": ["UUID"], "subcategories": ["UUID"], "preferredOrder": 1,
  "includeInShuffle": true, "showInTopLevel": true, "pointsOfInterest": {},
  "previewImage": "https://…png", "url-4K-SDR-240FPS": "https://…mov", "group": "(optional)" }
```
The top level is `{version: 1, localizationVersion, assets[137], initialAssetCount, categories[4]}`. Each category has `subcategories[]` with `{id, localizedNameKey, localizedDescriptionKey, representativeAssetID, previewImage, preferredOrder}`.

### 2.4 Video format Apple ships **[O]** (Tahoe Day)
- `hvc1` (HEVC), **3840×2160**, nominal **240 fps** (HEVC temporal-scalable "240p" stream; the name contains `rate12000_240p`), **10-bit**, Rec.709 SDR, about 12.4 Mbit/s, **300 s**, no audio.
- **[?]** Whether a plain 30/60 fps HEVC 1080p/4K file plays correctly. It probably does, because AVFoundation is the player, but test it.

## 3. Candidate approaches for Halcyon, safest first

| # | Approach | Admin? | Survives manifest refresh? | Status |
|---|---|---|---|---|
| A | **Swap video**: replace `videos/<id>.mov` of an Aerial the user has selected with our rendered HEVC loop (same UUID) | no | probably, unless ETag or redownload logic replaces it **[?]** | test first |
| B | **Add entry**: append our own asset (new UUID, custom category "Halcyon") to the user `entries.json`, put the video in `videos/`, and select it in System Settings | no | **no**: the refresh rewrites `entries.json`, so Halcyon must re-apply it (watch the file with FSEvents) | test |
| C | **Manifest override**: `AerialManifestURLOverride` → our own tar (Apple entries + ours) | no **[?]** | yes, if honored | needs decompilation |
| D | **Static fallback**: desktop picture = `renderStill()` | no | yes | known to work |

Always keep a backup of every file we touch and offer an "Undo all" that restores the originals. Never leave the system worse off than we found it.

## 4. Next RE steps
1. Decompile the users of `AerialManifestURLOverride` and `manifestVideoStorageURL` to get the domain, accepted schemes, and whether it checks file integrity (ETag/hash).
2. Find how a selected Aerial is encoded in `Index.plist` → `Configuration` (decode the bplist when an Aerial is selected).
3. Experiment A on a disposable Aerial, with a backup: does the desktop **and** the lock screen show our loop? Is the file restored after a reboot or manifest refresh?
4. Check `/usr/libexec/wallpaperexportd` and `WallpaperAgent.app` for a cache of rendered lock-screen frames (the lock screen may use an exported snapshot instead of live video).

## 5. Result of experiment A (2026-11-27)

- Swapped `videos/4C108785-….mov` (Tahoe Day, 4K 240 fps 10-bit HEVC, 467 MB) for a Halcyon export:
  **HEVC `hvc1` 8-bit, 3840×2160, 30 fps, 30 s, ~50 MB, no audio**. The original was moved to Halcyon's backup folder.
- The user selected Tahoe Day in System Settings > Wallpaper and locked the screen. **The lock screen played the koi loop.**
- **[O]** So the lock screen reads the *user* store (`~/Library/Application Support/com.apple.wallpaper/aerials/videos/`).
  It doesn't verify a hash, ETag or frame rate: a plain 30 fps 8-bit HEVC is accepted. No admin rights or process restart were needed.
- **[?]** Still open: whether a reboot or the scheduled manifest refresh (`scheduledUpdateDate`) re-downloads and replaces the file (the `LastETag` xattr suggests a conditional re-download). Re-check after the next restart. If it is replaced, re-apply it on an FSEvents watch.
