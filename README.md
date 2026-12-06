<p align="center">
  <img src="Resources/AppIcon.png" width="112" alt="TrackballScroll app icon" />
</p>

<h1 align="center">TrackballScroll</h1>

A minimal, native macOS menu bar utility that turns a trackball (built for the [ZSA Voyager](https://www.zsa.io/voyager) with the Navigator trackball, and works with any trackball or mouse) into an **Apple Magic Trackpad–style momentum scroller**.

Hold or toggle any key, modifier, shortcut, or mouse button and roll the ball — pages respond with weighted, continuous 120Hz glide, rubber-band bounce, and instant catch-to-stop.

<p align="center">
  <img src="docs/screenshot.png" width="320" alt="TrackballScroll menu bar panel" />
</p>

## Features

- **Flexible Triggers (Hold or Toggle):** Register multiple triggers at once — standalone modifiers (`Left Shift`, `Right Option`), modifier chords (`L⌃ L⌥`), modified keys (`⇧⌘P`, `⌥G`), plain keys (`G`, `F15`, `Space`), or mouse buttons (`Middle Click`, `Mouse 4/5`).
- **Transparent Tap-Through:** Regular typing keys bound in Hold mode (like `G`) still type normally on quick taps and fast touch-typing rollover (`g` → `o`), while holding + rolling scrolls.
- **Modifier-Friendly Scrolling:** Only strips the modifier currently being *held* as a scroll trigger (e.g., holding `Left Shift` still scrolls vertically instead of horizontally), while passing through other modifiers so `⌘ + Scroll` / Accessibility Zoom works natively.
- **Magic Trackpad Physics:**
  - **120Hz critically damped direct smoothing** turns uneven thumb rolls into fluid motion with 100% pixel conservation and instant direction reversal
  - **Continuous exponential glide** (identical feel on 60Hz and 120Hz ProMotion displays) with native macOS `scrollPhase` / `momentumPhase` events
  - **Instant catch-to-stop** when pressing your trigger or clicking while coasting
  - **Smart Axis Lock**, Vertical Only, or Free 2D modes
- **Lightweight & Reliable:** Dedicated high-priority event-tap thread (0% CPU when idle), automatic recovery from tap timeouts and sleep/wake cycles, and guaranteed cursor unlock on exit.

## Install

### Download from GitHub Releases

1. Download the latest `TrackballScroll-v*.dmg` (or `.zip`) from [Releases](https://github.com/jmorrell/macos-trackball-momentum-scrolling/releases).
2. Drag `TrackballScroll.app` into `/Applications` and open it.
3. Click the menu bar icon (`⇅`) and grant **Accessibility** permission in **System Settings → Privacy & Security → Accessibility**.

*(If a release build is ad-hoc signed without Apple notarization, macOS may block first launch — run `xattr -dr com.apple.quarantine /Applications/TrackballScroll.app` once.)*

### Build from Source

Requires macOS 14+ and Xcode 16+ (Swift 6).

```bash
git clone https://github.com/jmorrell/macos-trackball-momentum-scrolling.git
cd macos-trackball-momentum-scrolling
make install
```

#### Keeping Accessibility Permissions Across Rebuilds

`scripts/build-app.sh` automatically signs `TrackballScroll.app` with your `Developer ID Application` or `Apple Development` certificate if one is in your login Keychain, so macOS preserves Accessibility permission across every rebuild.

If you don't have an Apple Developer certificate, run:

```bash
make setup-cert
make install
```

This creates a local self-signed `TrackballScroll Local` code-signing certificate once so rebuilds keep permissions.

## Development

```bash
make test     # Run Swift Testing suite (ScrollCore + CGEvent bridge)
make build    # Debug build
make run      # Build release .app and launch from ./build
make install  # Build release .app, copy to /Applications, and launch
make release  # Build .dmg, .zip, and SHA256SUMS.txt in ./build
```

## Publishing a Release (GitHub Actions)

Tagging and pushing a version automatically builds a universal (`arm64` + `x86_64`) `TrackballScroll.app`, packages `.dmg` + `.zip` + `SHA256SUMS.txt`, and publishes a GitHub Release:

```bash
git tag v1.0.0
git push origin v1.0.0
```

### Optional: Automatic Developer ID Signing & Notarization in CI

Release builds work out of the box with ad-hoc signing. To enable signed & notarized releases automatically in GitHub Actions, add these repository secrets under **Settings → Secrets and variables → Actions**:

| Secret | Description |
| --- | --- |
| `MACOS_CERT_P12` | Base64-encoded `.p12` export of your `Developer ID Application` certificate |
| `MACOS_CERT_PASSWORD` | Password protecting the `.p12` file |
| `APPLE_ID` | Apple ID email for `notarytool` |
| `APPLE_TEAM_ID` | 10-character Apple Developer Team ID |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password generated at [appleid.apple.com](https://appleid.apple.com) |

## License

MIT — see [LICENSE](LICENSE).
