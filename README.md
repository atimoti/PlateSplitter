# Plate Splitter

A native macOS app that separates an image into printing plates using ICC output profiles, composes each plate as a page with borders, registration marks and a calibration wedge, and exports grey plates at any resolution.

Pure AppKit and CoreGraphics. No SwiftUI, no Swift macros, no third-party dependencies — it builds with the command line tools alone.

## What it does

- **Separates** into RGB channels, CMYK through an ICC output profile, CMYKOGV (7 colour), or CMYK + N inks.
- **Reads the output profile's own LUT tags** (`mAB `, `mBA `, `mft2`, `mft1` with `curv`/`para` curves, matrices and CLUTs) to drive the N-channel separation — ColorSync is not used.
- **Extra inks** are one plate per channel the profile declares, each with a weighted mix of the process plates, a combine rule, gain, curve, threshold and ink substitution. Inks can split into light and dark plates at a handoff density, with a drag-to-edit handoff curve editor.
- **Process plates C, M, Y, K** can split into light and dark plates the same way.
- **16-bit throughout**: density is a 16-bit sample from import to export, the page is drawn in 16 bits, the composite proof is 16-bit sRGB, and export writes 8- or 16-bit TIFF/PNG.
- **Page**: automatic (image plus border band) or fixed size, with presets for the ISO A and B series, photo sizes and ANSI A–E, portrait or landscape, and fit / fill / native placement.
- **Border**: margin, frame offset, single or double rule, corner radius, frame density, invert; optional ink fill of any combination of margins.
- **Border text**: any combination of the four margins, with tokens such as `{name}`, `{abbr}`, `{dpi}`, `{profile}`, `{lab}`, `{date}`.
- **Registration marks**: target, crosshair or crop marks, per-corner selection, scale, offset, weight.
- **Tint step wedge**: 21 steps by default, any low/high tint, labels, outline, reversal, invert.
- **Per-plate overrides** for border text, wedge, marks, margins, polarity and band fill — with inheritance from the global setting.
- **LAB naming**: reads each channel's solid patch through the profile as CIELAB and can name inks from the measured colour.
- **Visual editing on the proof**: drag the frame edge, border text, wedge or marks; arrow keys nudge 0.25 mm, Shift 1 mm.
- **Presets**, remembered between launches, plus preferences, section order, zoom, units (mm/in, display only) and proof rulers.
- **Handles large images** — 100 megapixels and beyond — with resolution-matched preview rendering.

## Requirements

| | |
|---|---|
| macOS | 13.0 or later |
| Toolchain | Command Line Tools for Xcode (`xcode-select --install`). Full Xcode is **not** required. |
| Dependencies | None |
| Architecture | Universal by default (builds for the host architecture) |

## Build

```bash
git clone https://github.com/<you>/plate-splitter.git
cd plate-splitter
swift build -c release
swift run -c release
```

`swift run` launches the app directly from the build products. To produce a real `.app` bundle:

```bash
./make-app.sh --run
```

`make-app.sh` builds the release binary, assembles `dist/Plate Splitter.app` with an `Info.plist`, ad-hoc signs it, and writes `dist/PlateSplitter.zip`.

| Flag | Effect |
|---|---|
| `--run` | build, bundle, then launch |
| `--install` | copy the app into `/Applications` |
| `--dmg` | also write a disk image |
| `--no-sign` | skip codesigning |

| Variable | Default |
|---|---|
| `VERSION` | `1.0.0` |
| `BUNDLE_ID` | `com.platesplitter.app` |
| `MIN_MACOS` | `13.0` |
| `SIGN_IDENTITY` | `-` (ad-hoc) |

### Installer disk image

```bash
./make-dmg.sh --build
```

Writes `dist/PlateSplitter-<version>.dmg`, containing the app and an `Applications` symlink so it installs by dragging. `--notarize` submits and staples, but needs a Developer ID signature first.

### Custom icon

Drop an `AppIcon.iconset/` folder or an `AppIcon.icns` file into `Resources/` and `make-app.sh` picks it up. Without one the app uses the generic icon.

## Gatekeeper

Builds from this repository are **ad-hoc signed**, which is enough for the machine that built them. On any other Mac, Gatekeeper blocks the download until you allow it:

- **Right-click the app ▸ Open**, then Open again in the dialog; or
- `xattr -dr com.apple.quarantine "/Applications/Plate Splitter.app"`

To distribute without that friction you need an Apple Developer ID:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./make-app.sh
xcrun notarytool store-credentials "AC_PASSWORD" \
  --apple-id you@example.com --team-id TEAMID --password <app-specific-password>
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./make-dmg.sh --notarize
```

## What it produces

Each export writes, per plate:

- a **greyscale plate** — paper is white, solid ink is black, 8- or 16-bit per the export setting;
- the page furniture in the margin band: frame, border text, registration marks, calibration wedge, optional band fill;
- optionally a **composite proof** combining all plates.

A `plate-manifest.json` records the image, profiles, separation mode, DPI levels and every plate with its channel, coverage, LAB value and file name.

Export options: TIFF or PNG; any combination of 150, 240, 300, 360, 600 and 720 dpi; resampling each plate to the export resolution (so every level prints the same physical size) or exporting at native pixels.

## Limitations and known behaviour

**Plates are not screened.** They are continuous-tone greyscale separations. There is no halftone screening, no trapping, no imposition and no PDF/X output — hand the plates to your RIP or imagesetter as you would any grey TIFF.

**No black point compensation.** Rendering intent is selectable (perceptual, relative colorimetric, saturation, absolute) but nothing maps source black onto press black afterwards. Relative colorimetric leaves media black unmapped, which is the usual cause of shadow detail clipping when source and press blacks differ.

**Extra inks come from the profile, or are derived.** When the profile carries usable `B2A`/`A2B` LUT tags the N-channel separation is driven by them directly. If it does not — a CMM-only profile, or one whose tags this build cannot interpret — the app falls back to deriving the extra inks arithmetically from the four process plates and says so in the output. Extra inks are never invented beyond the channels the profile declares.

**Ink limit.** The total ink limit is applied on the arithmetic path. With the profile's own N-channel transform in use, the profile's limit governs and the app does not add a second one.

**16-bit CMYK contexts** are not offered by every macOS version. Where the system refuses one, that single conversion falls back to 8 bits and is lifted back to 16; the rest of the pipeline stays 16-bit.

**Resampling cannot add detail.** Exporting at 720 dpi from a 360 dpi separation interpolates. For genuine 720 dpi plates, raise the plate resolution and separate again.

**Proof, not prediction.** The composite proof shows how the plates combine; it is not a certified soft proof and does not simulate paper colour beyond the chosen rendering intent.

**One image per session.** No undo, no batch processing, no multi-page documents. Preferences are global rather than per profile or per preset.

**Not sandboxed.** The app reads and writes files you choose through the standard open and save panels and keeps preferences in `~/Library/Application Support/Plate Splitter/`.

## Project layout

```
Package.swift
Sources/PlateSplitter/
  main.swift              launcher and menus
  Models.swift            settings, ink definitions, ICC parsing
  InkSpec.swift           ink weights, LAB maths, profile sampling
  Separation.swift        arithmetic engine, page renderer, composite builder
  DeviceNTransform.swift  ICC LUT interpreter and N-channel engine
  CompositeProof16.swift  16-bit sRGB proof
  ProcessSplits.swift     light/dark plates for C M Y K
  SplitCurves.swift       handoff curves and editor
  PlateResample.swift     resampling to export resolution
  PlateExport.swift       bit depth and 8-bit quantise
  BorderMargins.swift     margins, band geometry, caption renderer
  Wedge.swift             tint step wedge
  MarginFill.swift        band fill
  PageSettings.swift      page sizes, series presets
  PageBand.swift          shared margin band
  PlateOverrides.swift    per-plate settings
  ProcessInkNames.swift   process plate naming
  JobModel.swift          job state, separation, composite, export
  UI.swift                AppKit interface
  VisualEdit.swift        on-proof editing overlay
  Units.swift             mm/inch display, proof rulers
  PreviewScrollView.swift panning scroll view
  OptionHelp.swift        option explanations and hover badges
  SectionOrder.swift      section reordering
  Presets.swift           named settings presets
  Preferences.swift       preferences persistence
make-app.sh               build and bundle the .app
make-dmg.sh               installer disk image
```

Supplied yourself: ICC profiles. None are bundled — point the app at a source profile (what the image is already in) and a CMYK or multi-channel output profile.

## Licence

Apache-2.0 — see `LICENSE`