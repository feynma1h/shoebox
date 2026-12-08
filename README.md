# Shoebox

Browse the photos and videos on your external drives, Apple Photos–style, on iPhone, iPad and Mac.
Shoebox never uploads anything, and changes files on your drives only when you ask it to.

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
- Sort menu at the top right of every page: oldest or newest first (date taken), recently
  modified, or by file name. The viewer pages in the same order, and the choice is remembered.
- Sidebar of drives with their folder trees; folder pages with cover tiles.
- Full-screen viewer: swipe / arrow keys to page, pinch / double-tap to zoom, filmstrip scrubber.
  The date and time sit above the media as in Photos ("Today", "Wednesday", "30 October", "5 March 2023").
- Swipe down on a photo or video to close the viewer, as in Photos: the media stays under your
  finger and shrinks a little while the viewer fades to reveal the grid behind, then flies back
  into its own (empty) cell when you let go, cropping to the square on the way. Moving back up
  before letting go cancels. Videos keep playing through it. With Reduce Motion on, the viewer
  fades out instead. (iPhone and iPad; on the Mac the viewer closes with Esc or the back button.)
- Videos start playing as soon as they are opened or paged onto, muted and looping; the speaker
  button turns the sound on for the rest of the viewing session.
- Info: swipe up on a photo or video (or use the info button, ⌘I) for a Photos-style card with date,
  file name, camera, lens, size and exposure, plus drive, folder and GPS coordinates as text.
  Swipe down on the media to put it away (a second swipe down closes the viewer). Under the media
  on a portrait iPhone, beside it elsewhere.
- Share, Copy and Duplicate a photo or video, and Delete it, from the long-press (or right-click)
  menu, in Photos' order; on the Mac also Edit ▸ Copy (⌘C) and the Image menu (Duplicate ⌘D,
  Delete ⌫, Move to Recently Deleted ⌘⌫). Duplicate writes "Name copy.jpg" next to the original
  with the same dates. Delete asks first and moves the file into a hidden Recently Deleted
  folder on its drive; the Recently Deleted page (in the sidebar) recovers it or deletes it
  permanently, and items are removed for good after 30 days.
- Drives added by earlier builds, which only asked to read them, are offered once to be picked
  again so Shoebox may change files there; until then Duplicate and Delete say why they are off.
- Fast on return visits: the index and thumbnails are cached privately on the device
  (Settings → Storage shows the size and clears it).

## Privacy design

- No networking code anywhere, no third-party code, no analytics, no logging.
- The Mac build is sandboxed with **no network entitlement** (the OS blocks all connections) and
  access only to folders you pick. On iOS there is no such OS switch; the guarantee is that
  the app contains no networking code.
- Nothing leaves the device except through Share, which you start yourself. Copy stays on this
  device (no Universal Clipboard). No drag-out, AirPlay or Picture in Picture.
- Files on your drives change only through Duplicate, Delete, Recover / Delete Permanently
  (and the 30-day clean-up of Recently Deleted) or an editor's Save as Copy.
- Caches and the drive list live in the app's own container and are excluded from device backups.

## Project layout

See `docs/ARCHITECTURE.md` for architecture, rules and build/test commands.
`scripts/make-sample-media.swift` generates a fake drive for testing;
`scripts/make-app-icon.swift` regenerates the icon.

## Status

Tested: unit tests (macOS), and by hand on the iPhone 17 Pro and iPad Pro 11" simulators and as a
sandboxed Mac app, all against generated sample media (124 files). The swipe-down close was
measured frame by frame against Photos on iPhone (iOS 26.5 and 27.0) and iPad (iOS 26.5) simulators.

Not yet tested — worth checking first:

- **A real external drive on a real device.** Plug/unplug handling, bookmark persistence across
  relaunch, and eject-while-viewing are implemented but have only been exercised with folders.
- **Real camera files** (RAW, HEIC from iPhone, Live Photos, HDR) and **large libraries**
  (index tested to 100k synthetic items; never profiled on a slow USB drive).
- Mac trackpad gestures in the viewer (magnify, swipe to page) — verified by code reading only.
- **Swipe down to close with real fingers.** Only scripted simulator touches have been used, which
  cannot rest still, add a second finger part-way, rotate the device mid-drag, or leave the app
  mid-drag. Worth trying on a device: letting go with the finger at rest, a second finger landing
  during the drag, rotating while dragging, a drag cut short by the Home indicator or Notification
  Centre, and the feel of the flight at 120 Hz. A file or drive disappearing mid-drag has only been
  simulated (the item list changing under the viewer), not done with a real drive.

Known gaps: animated GIFs show the first frame; HDR is not rendered as HDR; very large images are
capped (40 MP iOS / 80 MP Mac) at full zoom; on iOS an unplugged drive is only noticed on the next
failed read or when the app returns to the foreground; ⌘+/⌘− on Mac zoom the grid even while the
viewer is open; Live Photos appear as separate photo and video; places are shown as coordinates
only (a place name or map would need the network); with the info up on a portrait iPhone the media is
shown whole rather than cropped to fill as Photos does, and the panel follows the finger only loosely;
a swipe down that starts on the viewer's bars (rather than on the media) does nothing, the viewer
cannot be closed with a swipe from the screen edge or a pinch, and a swipe down in the first second
after opening is ignored (the viewer is full size after a quarter of a second, but the system's
opening transition keeps its rounded corners and dimming for most of a second more, and a drag
begun before it has finished would drag those along).
