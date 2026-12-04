# Shoebox

Browse the photos and videos on your external drives, Apple Photos–style, on iPhone, iPad and Mac.
Shoebox is a viewer only: it never uploads anything and never changes files on your drives.

## Run it

Open `Shoebox.xcodeproj` in Xcode 27, pick the **Shoebox** scheme and a destination
(My Mac, an iPhone/iPad simulator, or your device), and press Run.

- **Mac / simulator:** runs as is.
- **Your own iPhone/iPad:** connect and unlock it, then Run (set your team first: see `docs/ARCHITECTURE.md`, Signing).

In the app: plug in a drive, choose **Add Drive or Folder…**, and pick the drive (or a folder on it).
Shoebox remembers it and reconnects when the drive comes back.

## What it does

- Library grid of everything on your connected drives, grouped by Years / Months / Days / All,
  with pinch (or ⌘+ / ⌘−) to change density, photo/video filter, and search by name or folder.
- Sidebar of drives with their folder trees; folder pages with cover tiles.
- Full-screen viewer: swipe / arrow keys to page, pinch / double-tap to zoom, filmstrip scrubber,
  video playback, and an info panel (camera, lens, exposure, dimensions, GPS coordinates as text).
- Fast on return visits: the index and thumbnails are cached privately on the device
  (Settings → Storage shows the size and clears it).

## Privacy design

- No networking code anywhere, no third-party code, no analytics, no logging.
- The Mac build is sandboxed with **no network entitlement** (the OS blocks all connections) and
  **read-only** access to folders you pick. On iOS there is no such OS switch; the guarantee is that
  the app contains no networking code.
- No share, export, copy, drag-out, AirPlay or Picture in Picture.
- Caches and the drive list live in the app's own container and are excluded from device backups.

## Project layout

See `docs/ARCHITECTURE.md` for architecture, rules and build/test commands.
`scripts/make-sample-media.swift` generates a fake drive for testing;
`scripts/make-app-icon.swift` regenerates the icon.

## Status

Tested: unit tests (macOS), and by hand on the iPhone 17 Pro and iPad Pro 11" simulators and as a
sandboxed Mac app, all against generated sample media (124 files).

Not yet tested — worth checking first:

- **A real external drive on a real device.** Plug/unplug handling, bookmark persistence across
  relaunch, and eject-while-viewing are implemented but have only been exercised with folders.
- **Real camera files** (RAW, HEIC from iPhone, Live Photos, HDR) and **large libraries**
  (index tested to 100k synthetic items; never profiled on a slow USB drive).
- Mac trackpad gestures in the viewer (magnify, swipe to page) — verified by code reading only.

Known gaps: animated GIFs show the first frame; HDR is not rendered as HDR; very large images are
capped (40 MP iOS / 80 MP Mac) at full zoom; on iOS an unplugged drive is only noticed on the next
failed read or when the app returns to the foreground; ⌘+/⌘− on Mac zoom the grid even while the
viewer is open; Live Photos appear as separate photo and video.
