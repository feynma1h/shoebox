# Shoebox — architecture

Shoebox is a native iOS / iPadOS / macOS app for browsing photos and videos that live on
external storage (USB drives, SD cards, SSDs), with an Apple Photos–like experience.
It changes the user's files only when they ask it to (Duplicate, Delete, Recover, an editor's
Save as Copy) and never sends anything anywhere except through the system Share sheet.

## Hard rules

1. **No networking, ever.** No networking code of any kind: no URLSession, no
   Network.framework, no sockets, no WKWebView, no MapKit (map tiles are network), no
   analytics/crash SDKs, no CloudKit/iCloud, no remote images.
   The macOS sandbox has no network entitlement — never add one.
2. **Nothing leaves the device except through the user's explicit Share.** The system share
   sheet (`ShareButton`) is the only way out. Copy keeps the pasteboard to this device
   (iOS `localOnly`, macOS `.currentHostOnly`), so Universal Clipboard never carries it.
3. **Files on a drive change only through explicit actions:** Duplicate, Delete (a move into
   the source's hidden `.Shoebox Recently Deleted` folder), Recover / Delete Permanently in
   Recently Deleted (plus the automatic purge of items deleted more than 30 days ago), and an
   editor's Save as Copy. All of it goes through `MediaFileOperations` on the `DriveIO`
   queues. Nothing else writes, renames or deletes inside a source folder.
4. **Caches stay app-private.** Thumbnails, the index and the source list live in the app's
   own Caches / Application Support directories only, excluded from backups.
5. No third-party dependencies. Apple frameworks only.

## Tech

- SwiftUI, single multiplatform app target `Shoebox` (iOS + iPadOS + native macOS, not Catalyst).
- Deployment: iOS 26.0 / macOS 26.0. Xcode 27, Swift 6 language mode,
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, approachable concurrency on
  (types are MainActor unless marked `nonisolated`; a `nonisolated async` func runs on the
  caller's actor unless marked `@concurrent`). Zero warnings is the goal.
- The Xcode project uses file-system-synchronized groups: any file created under `Shoebox/`
  or `ShoeboxTests/` is automatically in the target.
- Tests: Swift Testing (`import Testing`) in `ShoeboxTests/`.
- Platform differences via `#if os(macOS)` / `#if os(iOS)`; prefer shared SwiftUI.

## Layout

```
Shoebox/App/                 app entry
Shoebox/Core/Models/         shared value types
Shoebox/Core/Services/       Library facade, scanner, index, snapshots, thumbnails, metadata
Shoebox/Features/Library/    sidebar, grid, folders, settings, RootView
Shoebox/Features/Actions/    Share / Copy / Duplicate / Delete buttons, their host, Recently Deleted
Shoebox/Features/Viewer/     full-screen photo/video viewer
Shoebox/Resources/           assets, privacy manifest
ShoeboxTests/                unit tests
Config/                      entitlements, signing xcconfig
scripts/                     sample-media and app-icon generators
```

## Layering

- `Shoebox/Core/Models/Models.swift` — plain `Sendable` value types.
- `Library` (`Shoebox/Core/Services/Library.swift`) — the only type the UI talks to: sources,
  queries, thumbnails, metadata. Everything else in `Core/Services` is an implementation detail.
- `MediaViewerView(items:currentID:onClose:)` — the viewer's entry point; the library UI
  presents it (full-screen cover on iOS, in the detail column on macOS).

Drive I/O (enumeration, EXIF reads, image decodes, file actions) runs on dedicated Dispatch
queues (`DriveIO`), never on the main actor or the Swift cooperative pool.

## File actions

- `Library` (`LibraryActions.swift`): `copyToPasteboard`, `duplicate`, `moveToRecentlyDeleted`,
  `recover`, `deletePermanently`, `recentlyDeletedItems`, `writeAccess(for:)`. Each updates the
  index at once (`applyLocalChange`), so grids change without a rescan; paths deleted while a
  scan runs are kept out of that scan's later batches.
- Recently Deleted: `<source root>/.Shoebox Recently Deleted/<uuid>/<original name>` plus a
  `record.json` (original path, deletion date, index metadata). The scanner skips the folder.
  Each scan of a source first purges entries older than 30 days.
- Access: bookmarks are read-write (macOS entitlement `files.user-selected.read-write`).
  Sources added by older read-only builds decode with `hasWriteGrant == false`; on macOS
  their writing actions are disabled (`WriteAccess.needsGrant`) and the user is asked once
  per drive to pick the folder again. A read-only volume reads as `WriteAccess.readOnly`.
- UI (`Shoebox/Features/Actions`): `ShareButton(item:)`, `CopyButton`, `DuplicateButton`,
  `DeleteButton(item:)` (Photos-style confirmation), `MediaActionMenuItems(item:)` (Copy,
  Duplicate, divider, Delete) and `WriteAccessNote(sourceID:)`. They need a
  `.mediaActionsHost()` above them for the confirmation and error alerts: the library window
  has one; a full-screen cover (the iOS viewer) needs its own inside the cover.
- Mac menus (`ShoeboxCommands`): Edit ▸ Copy (⌘C), Edit ▸ Select All (⌘A) and the Image menu
  (Share, Duplicate ⌘D, Delete ⌫ with confirmation, Move to Recently Deleted ⌘⌫) act on the
  viewer's item when it is open, otherwise on the grid's selection
  (`FocusedValues.selectedMediaItems`, published by the top browser page).
- Many items (`LibraryBulkActions.swift`): `copyToPasteboard(_:[MediaItem])`, `duplicate(_:)` and
  `moveToRecentlyDeleted(_:)` return a `BulkActionOutcome` (successes and per-item failures); each
  drive's files are handled in one `DriveIO` job and the index is changed once at the end, so the
  grid updates once. UI: `BulkShareButton` (one share sheet with every file), `BulkCopyButton`,
  `BulkDuplicateButton`, `BulkDeleteButton` ("Delete 12 Photos" confirmation naming the drives),
  `BulkActionMenuItems`, `WriteAccessNotes`; the host's controller has `requestDelete(_:onConfirm:)`,
  `delete(_:)`, `copy(_:)`, `duplicate(_:)` for arrays, with one alert summing up failures.
  Duplicate and Delete are disabled unless every selected item's drive can be changed.

## Multi-select

- `GridSelection` (`Grid/GridSelection.swift`) is a value owned by each `MediaBrowserPage` and
  bound into the grid and toolbar: selected ids, an anchor and a lead (⇧ ranges, arrow keys), the
  iOS select mode, and the state of a swipe-to-select drag. After every reload the page prunes it
  to the items still in the grid (deleted, gone with a drive, or hidden by filter or search).
  Switching the sidebar makes a new page, so its selection starts empty; a pushed folder page has
  its own and the page below keeps its.
- iPhone / iPad: Select (top right, the prominent glass style) enters select mode: the title reads
  "N Photos Selected", a tap toggles a cell (blue checkmark, veiled picture) instead of opening it,
  the sort menu stays at the top right in one capsule with a ⋯ menu (Copy, Duplicate, Select All /
  Deselect All, write-access notes), the system's close button (`Button(role: .close)`) beside it
  leaves, and the bottom bar holds Share, the count and Delete. Delete and Duplicate end select
  mode. Select starts disabled on a page still loading; it takes a new identity once enabled, or
  the prominent glass kept its disabled look. Swipe to select:
  `SwipeToSelectGesture` (`Grid/SwipeToSelect.swift`, a `UIPanGestureRecognizer` that only
  begins on a sideways start, and that the scroll view's pan waits for) plus `GridHitTester`,
  which visible rows keep told of their frames in the grid's content space while select mode is
  on; holding the finger near the top or bottom edge scrolls on.
- Mac: click selects one, ⌘-click toggles, ⇧-click / ⇧-arrows extend from the anchor, arrows move
  a single selection, Esc clears, ⌘A selects all; a Share button in the toolbar shares the
  selection.
- The context menu of a selected cell (in a selection of several) acts on the whole selection;
  any other cell's menu acts on that item alone.
- The grid's long-press menu lifts the whole photo as its own preview; while it is up,
  `GridModel.reload` holds back new snapshots (`CellMenuPresence`), so a scan cannot shift
  the cells under an open menu.

## Grid grouping, sorts and covers

- `GridGrouping` is Years · Months · All (a stored `days` becomes `all` via `StorageKeys.migrate`).
  On the Mac it is the system segmented control in the middle of the toolbar: a macOS toolbar's
  segmented control draws no track, so the bar's glass is its track and the segments share the
  bar's width. On iPhone and iPad it is our own `GroupingSwitch`, centred in the bottom bar as in
  Photos ("All Photos" on iPad, as there). The system segmented control gave each segment only
  its label plus a narrow margin (70 pt here against Photos' 74 pt on iPhone in portrait, 93 pt in
  landscape, 113 pt on iPad), and on iOS 27 no option widened it: `.controlSize`, `.fixedSize()`,
  a flexible frame and the bar's glass all left it as it was. `GroupingSwitch` is one button per
  segment, its label in the segmented control's `.subheadline` with the system's default
  horizontal padding, all as wide as the widest label (`EqualWidthHStack`); a filled capsule
  slides behind the chosen one (`matchedGeometryEffect`, `.snappy`). It sits on the bar's shared
  glass, which is its track, so the bar sets the track's height and the inset around the pill. No
  size is typed. VoiceOver and adjust gestures get the system segmented picker through
  `accessibilityRepresentation`. Measured on iOS 27.0: segments 84 pt on iPhone (Photos 74 / 93),
  101 pt on iPad (113); track height 48 pt on iPhone, 43 pt on iPad (Photos 47 / 44).
  Years and Months are card views (`Grid/DateCardsView.swift`) built from `GridSnapshot.years` /
  `.months` (`DateCard`), derived off the main actor with the rest of the snapshot.
- Two sorts: `grid.sort` for the Library (default Oldest First, opening at the newest end) and
  `folders.sort` for folder pages (default Newest First, opening at the top).
- A folder's cover is the first item its page shows (`FolderCoverRule`: the folder sort, and
  whether subfolders are included). `FolderTree` keeps the first item in all four orders, for
  everything below a folder and for its own files, up to date incrementally during scans.
- On iPhone and iPad the page subtitle shows the dates on screen once the page is scrolled away
  from the end it opened at (`VisibleDatesLabel`, `PageLargeTitle`).

## Viewer chrome

- iOS: the bars are system toolbars (`ViewerToolbar`: `.toolbar`, `ToolbarSpacer`,
  `toolbarVisibility`). A portrait iPhone has a top and a bottom bar; landscape and iPad put every
  action in the top bar. The filmstrip and video controls (`ViewerFloatingControls`) float over the
  media at the bottom of the safe area. `ViewerChromeLayout` is built from the measured safe area
  and floating controls, and the Live Text button keeps clear of it. The media keeps its
  full-screen fit; the bars and controls cover its edges.
- A tap shows or hides the chrome in one animation (`ViewerModel.toggleChrome`): the floating
  controls are inserted and removed with a transition, so they stay put while the bars leave.
- The video page wraps its player layer in a scroll view that does not scroll
  (`ViewerVideoPlayerView`), as the photo sits in its zoom view, so the bars draw their scroll edge
  effect over a video too.
- The ⋯ menu gets plain `ViewerMenuEntry` values and is `.equatable()`, so library revisions,
  playback and image loading do not rebuild it while it is open. The trash button asks in a
  `.deleteConfirmation` grown from its toolbar button.
- Info (`InfoPanelView`, one grouped `Form`): on a narrow, tall window (iPhone portrait,
  `infoIsStacked`) it sits under the media, which moves up into a band as tall as its shape asks
  (`ViewerMath.infoMediaHeight`, kept to `Metrics.Viewer.Math.infoMediaShare`). One progress value
  (`ViewerModel.infoProgress`) drives the media (`InfoRevealEffect`), the panel and the chrome, and
  follows the finger 1:1 on the media or on the panel (`InfoPanelDragBridge`). Elsewhere, and on
  the Mac, it is a frosted card in the top-trailing corner of the safe area, over the media, as tall
  as its content, starting from a scaled width; a swipe down with it open closes the card.
- Mac: the window toolbar holds back, date, Info, Share and Edit; there is no bottom bar and no
  filmstrip. A single click on the media does nothing; a double-click closes the viewer
  (`ViewerDoubleClickMonitor`, which reads the window's events because VisionKit's views take the
  clicks). Videos open paused in AVKit's `AVPlayerView` (`ViewerAVPlayerView`) with its floating
  controls; sharing, Picture in Picture and AirPlay are off, and Shoebox's Live Text and right-click
  menu sit between the picture and the controls.

## Editor

- `EditorView(item:onClose:)` (`Shoebox/Features/Editor`) opens the photo editor (Adjust, Filters, Crop)
  or, for a video, `VideoEditorView` (Video: trim and mute; Adjust, Filters, Crop). `VideoEditorModel`
  keeps the recipe and history in an `EditorModel` that edits the frame at the playhead, and its player
  renders the same recipe live. As in Photos, the Video tab has a mute button beside × and the other
  tabs the undo capsule (⌘Z / ⇧⌘Z work in all of them).
  Both follow the system appearance, as Photos' editor does (`EditorStyle`).
- The canvas always shows the uncropped image; `EditorCanvasLayout` scales and clips it to the crop,
  so changing mode only changes the insets and Crop is one continuous zoom. In Crop the page turns
  `EditorStyle.cropBackground`, `CropMarks` are drawn in the text colour outside the box, and after a
  drag the crop refits the area.
- Presentation: a full-screen cover on iPhone and iPad (`ViewerWithActions`); on the Mac the editor
  takes the viewer's place in the window (no sheet), in the dark appearance on black, as Photos for
  Mac's does. Nothing fades: each viewer page records its frame in the window (`editorHandoff(id:)`,
  the only editor code in the viewer, on `ViewerPage`), the editor first draws the viewer's cached
  picture (`EditorModel.placeholder`) fitted in that frame (`isAtHandoff`), exactly where the viewer
  had it, and once its canvas is laid out moves it to its place as the editor's sidebar slides in.
  `EditorHandoffBlend` works out both ends of the move in every frame, so the photo stays put in
  the window while the canvas itself moves. The library's sidebar goes at once, not animated, in
  the editor's first frame, with the switch to the dark appearance (`EditorLibrarySidebar` sets
  `RootView`'s `librarySidebar` column visibility to `.detailOnly` with animations disabled);
  closing runs the move backwards, then gives the sidebar back the same way in the frame the
  viewer returns. The split view animates a column on AppKit's own timing, and the collapse was
  the opening's costliest work (about 130 ms in one frame, then the sidebar's list laid out again
  at every width), so inside the move it made the move stutter: with the base branch's animated
  collapse, Instruments' Animation Hitches counted 21 hitches over an opening and closing (worst
  200 ms, during the move); with the collapse out of the move, 14, the long ones at the two swaps
  where nothing is moving. The full-size picture is decoded only once the move has ended. The editor reports
  that it is open (`MacEditorIsOpen` preference), and `RootView` is the window appearance's only
  owner: its `preferredColorScheme` is dark while editing and otherwise the system's own scheme,
  named outright (`SystemAppearance`; with nil, SwiftUI's views stayed dark). Nothing sets
  `NSWindow.appearance` by hand: with two owners the window turned light after the app went to the
  background and came back. The editor draws its black page itself (`EditorStyle.background`).
  While editing, `RootView` also removes the sidebar button (`.toolbar(removing: .sidebarToggle)`
  on the sidebar column, the only place it takes effect), and the sidebar starts shown on the Mac
  (`.all`), so a window closed while editing does not come back collapsed with its button in the
  toolbar's overflow menu. The sidebar's own toolbar items exist only while its column shows
  (`SidebarView(isColumnShown:)`); the Mac has no + there at all, since at the window's smallest
  the sidebar's part of the bar has room only for its button.
- `EditorScaffold` lays both editors out by size class. Compact: the picture over `EditorPanel`
  (name, row, ruler) with `EditorModePill(axis: .horizontal)` in the bottom bar, as Photos for
  iPhone's. Regular on iPad, as Photos for iPad: `EditorModePill(axis: .vertical)` at the picture's
  leading side, the picture, and a slim column at its trailing side, always shown (there is no
  button to hide it); the top bar names the tab. The pill is one glass capsule of buttons, each an
  icon over the mode's name, sized to its content with the system's default padding and spacing;
  the chosen mode is primary with a small yellow marker (above its icon on iPhone, beside it on
  iPad, where `EditorMarkedIcon` places it in the capsule's padding so it takes no room). Only the
  Mac keeps the segmented switch. The column is
  `EditorPanel(axis: .vertical)`, whose `EditorColumnLayout` is exactly as wide as
  the row and ruler side by side (scaled control size and default spacing, no width typed in). Every
  tab, the video editor's Video tab included, keeps the row's and ruler's room, so the column is one
  width in all of them and the picture never moves when the tab changes; a long name shrinks to fit.
  The picture takes whatever the pill and the column leave. In Crop on iPhone and iPad, Reset
  (`EditorResetPill`, a system rounded rectangle) is centred at the top of the crop area, the same
  place for every photo and crop, over the box when the box reaches it, as in Photos.
  Regular on the Mac: the system inspector holding `MacEditorSidebar`, Photos for Mac's sidebar
  (full height; see the toolbar paragraph below).
  Each panel (`MacSidebarPanel`) has its name in capitals (ADJUST, FILTERS, CROP, VIDEO) over its
  only fixed divider, then its tools in a scroll view. Not a `List`: a list row tracks a
  mouse-down itself before SwiftUI's gestures see it, so the bars lost the start of quick drags and
  drags that began off their text. Adjust's groups are `DisclosureGroup`s (symbol and name, then
  Revert once the group changed, AUTO in an outlined capsule where it has one and the on/off
  checkmark), divided only while both neighbours are closed. Light, Color and Black & White show
  `MacPreviewStrip`: the photo rendered at the middle of each of N equal shares of the group's
  range (`EditorModel.previews(of:at:)`, off the main actor from the filter tiles' small source),
  N being how many fit at the strip's height and the photo's shape; a thin white line is the
  handle and a click or drag sets the value under the pointer. The other groups' summaries, their
  Options, Auto Enhance's and a filter's strength, and Straighten (in degrees) are
  `EditorBarSlider`s: the rulers' ticks (`EditorTicks`, the same ones `EditorRuler` slides) spread
  over the bar's width as a scale above it, lit under the pointer and thinned to the long ticks
  where they'd crowd closer than a mark; inside the rounded bar the name and value; a line in the
  accent colour at the value and a `.tint.tertiary` trail back to neutral. The whole bar and its
  scale take the drag (relative, snapping to neutral within half a tick), a double-click resets,
  VoiceOver adjusts a tick at a time. Filters are a list of the photo with each filter
  (`filterThumbnails`) and its name, the picked one outlined in white on a highlighted row, its
  Intensity above. Crop has no dividers: Straighten, Flip, then the aspect ratios as a list with
  the portrait / landscape switch beside their heading, each with an outline of its exact shape
  fitted into an SF Symbol's box at the row's text size (freeform dashed), named as it stands
  ("3:4" in portrait). The Video tab is `MacVideoSidebar`. Mac values show as −1.00…1.00 with two
  decimals (`EditorMacValue`); iPhone and iPad keep −100…100. AUTO is `.caption2` in a capsule half
  a mark deep above and below.
  The Mac's panel is an inspector running the window's full height, with its own part of the
  window toolbar over it, as Photos for Mac's. AppKit gives an inspector that only when it belongs
  to the window's split view (one inside the detail column, where the editor is, stays under the
  window's single toolbar band), so `RootView` holds it (`editorPanelHost`) and the open editor
  hands it its panel and the panel's toolbar items (`editorPanel`, through `EditorPanelSlot`). Three
  things keep AppKit from going round its constraint passes for good (each crashed it): the host
  draws the panel in a view whose only input is the slot (drawn on every redraw of the window's
  root, it built the toolbar items afresh, and the bar updated the root again); the inspector is
  never empty (`Color.clear` before an editor hands it a panel); and Save as Copy's focused value
  compares equal for the same photo (a closure that never did made the bar take its items again on
  every pass). The panel's closure is called when the
  host draws, so what it reads from the models keeps it current; the editor's own state it reads
  (Save as Copy in progress) is passed as `refresh`, which hands the host a fresh panel. The
  editor sets `isPresented` in its own animation, so the panel slides in as the photo moves from
  the viewer and out as it moves back.
  The Mac toolbar (`EditorToolbar`, in two parts, `EditorToolbarPart`), as Photos for Mac's. Over
  the photo: Revert to Original at the leading edge (shown once there is an edit; clears every edit
  in the editor, one Undo step; Done then removes the stored recipe), a glass button in an item of
  its own, and the segmented mode switch centred (the principal placement). Over the
  panel: one capsule holding ••• as `ellipsis.circle` (Save as Copy; no menu indicator, which
  would give it a capsule of its own), Info (the viewer's Info card over the picture, ⌘I) and
  `EditorMacTools` (Rotate `rotate.left` ⌘R, Auto Enhance `wand.and.stars`; mute in a video's
  Video tab), then a flexible `ToolbarSpacer` and Done on its own at the trailing edge, a word in
  the regular glass style. Revert, Done and the viewer's Edit are at the extra-large control size,
  which is the bar's own height for its items (36 pt here, as the switch and the capsule), so
  every control at the top of the viewer and the editor is one height. Save as Copy is also File ▸
  Save as Copy (⇧⌘S, `EditorCommands`, through the `editorSaveCopy` focused value). There is no
  Cancel button, no controls toggle (the panel always shows, as in Photos for Mac) and no Flip
  (Crop's panel has it): Esc closes, asking first when there are changes
  (`EditorCancelShortcut`). The mode switch is the toolbar item itself, on the
  bar's shared glass, with no `.fixedSize()`: the bar then draws the track and sizes the segments
  as it does its own (61×36 pt here), and the selected pill fills its segment. Inside an HStack or
  a `GlassEffectContainer` the same picker loses the bar's sizing (57×28, no track, the pill
  hugging its title), so Revert is a separate item. Buttons that draw their own glass (Revert,
  Done) hide the bar's glass behind them (`.sharedBackgroundVisibility(.hidden)`), or two
  outlines show.
  As in Photos for Mac, which grows its window when its editor opens and keeps that as the
  minimum while editing, the window grows to what the editor needs before its panel may show, and
  only then does the window's whole content get that minimum (`EditorPanelHost.fit`): shown in a
  narrower window, the panel and the window growing to fit it went round AppKit's layout without
  end (100% CPU, then a crash). What it needs is the photo's side of the bar plus the panel. The
  photo's side comes from off-screen stand-ins as the editor opens (`EditorPhotoBarProbe`): Revert,
  the switch at the extra-large size (a little wider than the bar draws it, so the room errs on the
  generous side) and where the window's own buttons end, with the system spacing twice before
  Revert and once after, mirrored so the switch stays centred. Not the bar's own items: in a narrow
  window they start in the overflow menu, and they move with the window. The panel's width is
  measured once it shows and kept for the next editor, so the first time the window grows twice
  (for the photo's side, then the panel), outside any layout. A window that can't grow that far
  (against the screen's edge) keeps the panel back. The window grows to the right, so the viewer's
  photo stays put for the opening move; when the editor closes (`EditorPanelSlot.editorWillClose`,
  in the frame the viewer takes over) it gets back the width it had, as Photos' does, so the viewer
  shows the photo exactly where the closing move left it. About 983 pt here, against Photos' 820:
  Revert sits beside the centred switch.
- Holding M shows the original (`editorHoldToShowOriginal`, which takes keyboard focus when the
  editor opens), as the press-and-hold on the picture does.
- Adjust's sliders: `EditAdjustment.dial` are Photos' iPhone/iPad sliders (the dial). The Mac adds
  `light` and `color` (summary sliders that move Exposure/Brightness/Shadows/Highlights and
  Saturation/Vibrance, through `EditRecipe.resolved(_:)`), Black & White (`blackAndWhite` intensity,
  `…Neutrals`, `…Tone`, `…Grain`) and Vignette's `vignetteRadius` / `vignetteSoftness`, grouped by
  `EditAdjustment.Group` (summary, options, whether it has Auto). They are ordinary adjustments: absent
  at 0, so older recipes decode and fingerprint as before, and unknown names from a later version are
  skipped. A group's Auto sets its sliders from `EditRenderer.statistics(of:)` (mean luminance,
  saturation and colour of a small copy; grey-world white balance).
- Edits are non-destructive `EditRecipe`s in `EditStore` (app storage, one JSON file per source).
  Fields added later decode with defaults and are only written when set, so older recipes keep
  their fingerprint (thumbnail cache keys).
- Tapping the selected adjustment (or Auto) switches it off with its value kept
  (`EditRecipe.disabledAdjustments`, `autoDisabled`); the renderer reads `effective(_:)`. On the Mac
  each group's checkmark switches all of its set sliders the same way. Filters have no such toggle (neither does Photos).
- Undo / Redo: `EditHistory` per editing session. Each discrete action is a step; gestures (a dial,
  slider, crop or trim-handle drag, a scroll through the filters) are grouped with
  `beginChange()` / `endChange()`. ⌘Z / ⇧⌘Z on a Mac or iPad keyboard.
- A video's recipe holds its `VideoTrim` and `isMuted` as well as any picture edits.
  `VideoEditRendering.composition(for:recipe:)` renders the picture edits with the photo chain
  (`AVVideoComposition(applyingFiltersTo:)`, sized to the crop). `VideoPlayback` plays only the trim
  (times count from its start), with that composition, silent when muted; grid badges, the Info panel
  and thumbnails use the trimmed length, the trim's first frame and the picture edits.
- Save as Copy: `Library.saveEditedCopy(of:recipe:)` for photos, `Library.saveEditedVideoCopy(of:recipe:)`
  for videos (`AVAssetExportSession`: passthrough when only trim or sound change, re-encoded with the
  composition for picture edits, without the audio tracks when muted), both "Name copy.ext" next to
  the original with its dates.

## Signing

`Config/Signing.xcconfig` optionally includes `Config/Local.xcconfig`, which is git-ignored.
To run on a device, create it with your team:

```
DEVELOPMENT_TEAM = XXXXXXXXXX
```

## Sizes and other numbers

Views hold no numbers. For every size, gap, limit, threshold, timing or colour take the first
that works: a system component or default; a value worked out from something else (a measured
size, the safe area, the size class, a fraction of the container); `@ScaledMetric` for custom
drawn parts; and only then a constant in `Shoebox/Core/Design/Metrics*.swift`, one file per area,
each with a comment saying why it cannot be a default. `0`, `1`, `2` and `0.5` are allowed for
counting, halving and centring. `scripts/check-literals.sh` enforces this over `Shoebox/Features`
and `Shoebox/App` (a few non-layout files are listed in it with their reason); a line that truly
needs a number ends in `// literal-ok: <why>`.

## Build / test

```
scripts/check-literals.sh
```


```
xcodebuild -project Shoebox.xcodeproj -scheme Shoebox -destination 'platform=macOS' build
xcodebuild -project Shoebox.xcodeproj -scheme Shoebox -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcodebuild -project Shoebox.xcodeproj -scheme Shoebox -destination 'platform=macOS' test
```

Sample media: `swift scripts/make-sample-media.swift <dir> 120` generates a fake drive
(photos in nested folders with EXIF dates, a few short videos, some junk files to ignore).

## DEBUG-only launch hooks

Environment variables, compiled out of release builds:

- `SHOEBOX_DEBUG_SOURCE=<abs folder>` — adds that folder as a source when none exist.
  In the simulator: `SIMCTL_CHILD_SHOEBOX_DEBUG_SOURCE=<path> xcrun simctl launch <udid> com.feynmath.shoebox`.
  The sandboxed Mac app can only read paths inside its own container this way
  (`~/Library/Containers/com.feynmath.shoebox/Data/tmp/...`).
- `SHOEBOX_DEBUG_OPEN=<filename fragment>` — opens the viewer on the first matching item.
- `SHOEBOX_DEBUG_INFO=1` — shows the info a moment after the viewer opens, as the Info button does.
- `SHOEBOX_DEBUG_TRACE=1` — prints the viewer's swipe-down dismissal and the grid's scrolling to
  standard output (`xcrun simctl launch --console-pty …` shows it), for scripted checks.
- `SHOEBOX_DEBUG_SCAN_DELAY=<seconds>` — the scanner pauses that long on every media file, as a
  slow drive would, so a scan lasts long enough to use the grid (e.g. its long-press menu) while it runs.
- `SHOEBOX_DEBUG_SLOW=<factor>` — stretches the swipe-down flight and spring-back, so a scripted
  touch can land in the middle of them.
- `SHOEBOX_DEBUG_LOAD_DELAY=<seconds>` — holds back the viewer's photo and poster loading, as a
  slow drive would.
- `SHOEBOX_DEBUG_ZOOM_AFTER=<seconds>` — zooms a photo as a double tap would, that long after it
  comes on screen.
- `SHOEBOX_DEBUG_DROP=current|all` with `SHOEBOX_DEBUG_DROP_AFTER=<seconds>` — takes the current
  item (or every item) away from an open viewer, as a file or drive disappearing would.
- `SHOEBOX_DEBUG_EDIT=<filename fragment>` — opens the editor on the first matching photo or video (full
  screen on iOS, its own window on macOS). With `SHOEBOX_DEBUG_EDIT_MODE=adjust|filters|crop`,
  `SHOEBOX_DEBUG_EDIT_TOOL=<adjustment, e.g. warmth>` and `SHOEBOX_DEBUG_EDIT_DEMO=1` (starts with a
  sample edit). It opens a video's trim editor for a video; `SHOEBOX_DEBUG_EDIT_TRIM=<start>,<end>` presets
  a trim, `SHOEBOX_DEBUG_EDIT_MUTE=1` mutes it, `SHOEBOX_DEBUG_EDIT_MODE` also takes `video`, `SHOEBOX_DEBUG_EDIT_OFF=1` switches the selected slider off, and on macOS
  `SHOEBOX_DEBUG_APPEARANCE=dark|light` shows the app in that appearance. With `SHOEBOX_DEBUG_OPEN=<fragment>`,
  `SHOEBOX_DEBUG_EDIT_IN_VIEWER=1` opens the viewer's own editor (on the Mac, in the viewer's window) and
  `SHOEBOX_DEBUG_EDIT_GROUPS=all|<group>,…` opens those Mac Adjust groups. See
  `Shoebox/Features/Editor/EditorDebugLaunch.swift`.
- macOS: `SHOEBOX_DEBUG_ACTIONS=right,info,dblclick@0.3:0.5,drag,click,esc,space` replays input
  events inside the app for scripted screenshots (see `Shoebox/Features/Viewer/ViewerDebugHooks.swift`).
