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

- Library grid of everything on your connected drives, with Years · Months · All at the bottom as
  in Photos. Years and Months are cards with a key photo; tapping a year opens Months there, a month
  opens All there. In All: pinch (or ⌘+ / ⌘−) to change density, photo/video filter, and search by
  name or folder. Once you scroll away from where a page opens, the line under its title shows the
  dates on screen ("21 Jul – 30 Aug 2026"); the item count comes back at that end (iPhone and iPad).
- Sort menu at the top right of every page: oldest or newest first (date taken), recently
  modified, or by file name. The viewer pages in the same order. The Library and folders keep
  their own choice: the Library defaults to Oldest First and opens at its newest end, folders
  default to Newest First and open at the top.
- Sidebar of drives with their folder trees; folder pages with cover tiles. A folder's cover is the
  first item its page shows, in the folder sort.
- Full-screen viewer: swipe / arrow keys to page, pinch to zoom (and double-tap on iPhone and
  iPad), filmstrip scrubber on iPhone and iPad. The date and time sit above the media as in Photos
  ("Today", "Wednesday", "30 October", "5 March 2023"). The bars are the system's toolbars; the
  media keeps its full-screen fit and the bars cover its edges. A tap hides or shows the bars and
  the controls together. In landscape and on iPad every action is in the top bar. The ⋯ menu holds
  Copy and Duplicate; the trash button's confirmation grows out of the button.
- On the Mac a single click on the media does nothing and a double-click goes back to the grid;
  pinch on the trackpad to zoom.
- Edit a photo or video (Adjust, Filters, Crop, and for videos trim and mute), non-destructively,
  with ✕ and ✓ as in Photos. Entering and leaving Crop is one continuous zoom; the crop box refits
  after a drag. Adjust, Filters and Crop are a glass pill of icons, as in Photos: at the bottom
  on iPhone, and on a full-width iPad at the picture's left, with the tools in a slim column at
  its right, as wide as the tools and the same width in every tab; narrower windows use the
  iPhone layout. On the Mac
  the editor opens in the viewer's window, as in Photos for Mac: the picture on the left, a sidebar
  on the right with Adjust's groups (Light, Color, Black & White, White Balance, Definition, Noise
  Reduction, Sharpen, Vignette), each a row with Revert (once it changed), Auto where it makes
  sense and an on/off checkmark; Light, Color and Black & White show a strip of previews across
  their range to drag along, and every slider is drawn as Photos for Mac's bar under a scale, with
  a blue line at the value and values from −1.00 to 1.00. Filters are a list of the photo with
  each filter; Crop has Straighten, Flip and the aspect ratios as a list with their shapes. The panel runs the
  window's full height with its own part of the toolbar: •••, Info, Rotate and Auto Enhance, then
  Done. Over the photo only Revert to Original (once there is an edit) and the Adjust / Filters /
  Crop switch, centred.
  The editor is dark on black, the library's sidebar goes while editing, and the photo moves from
  where the viewer showed it to its place beside the sidebar without a jump. Hold M to see the
  original.
- Swipe down on a photo or video to close the viewer, as in Photos: the media stays under your
  finger and shrinks a little while the viewer fades to reveal the grid behind, then flies back
  into its own (empty) cell when you let go, cropping to the square on the way. Moving back up
  before letting go cancels. Videos keep playing through it. With Reduce Motion on, the viewer
  fades out instead. (iPhone and iPad; on the Mac the viewer closes with Esc or the back button.)
- On iPhone and iPad videos start playing as soon as they are opened or paged onto, muted and
  looping; the speaker button turns the sound on for the rest of the viewing session. On the Mac a
  video opens paused in the system player, whose controls (play, scrubbing, volume) show while the
  pointer is over it; Live Text and the right-click menu work on a paused frame.
- Info: swipe up on a photo or video (or use the info button, ⌘I) for a Photos-style card with date,
  file name, camera, lens, size and exposure, plus drive, folder and GPS coordinates as text.
  Swipe down on the media to put it away (a second swipe down closes the viewer). On a portrait
  iPhone it sits under the media, which moves up, and follows your finger; on iPad, the Mac and a
  landscape iPhone it is a card floating over the media (as in Photos, it stays open while paging).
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
only (a place name or map would need the network); a swipe down that starts on the viewer's bars (rather than on the media) does nothing, the viewer
cannot be closed with a swipe from the screen edge or a pinch, and a swipe down in the first second
after opening is ignored (the viewer is full size after a quarter of a second, but the system's
opening transition keeps its rounded corners and dimming for most of a second more, and a drag
begun before it has finished would drag those along). Opening the viewer zooms the whole viewer
out of the cell, where Photos zooms only the photo. The Mac editor has no Curves, Levels, Selective
Color, Retouch or Red-eye yet, and its Auto buttons and Black & White are approximations of
Photos' own. Its Light, Color and Black & White summary sliders are plain sliders, where Photos
shows a strip of previews of the photo; its group symbols are SF Symbols where Photos has its own
artwork; and a video opens in the editor without the photo editor's move from the viewer. In the
video editor's Video tab the trim bar under the video makes the picture a
little shorter than in the other tabs. The iPad editor has no side-by-side compare
(the compare button shows the original), perspective correction or Markup, and Crop's page is a
fixed grey where Photos tints it from the picture. Years and Months sit on the plain background
rather than Photos' blurred wash, the Years · Months · All control is always shown, and the grid
does not zoom out as far as Photos' densest level with month chips. Opening the viewer's ⋯ menu
can lag by a few seconds while a drive is scanning (cause not yet found).
