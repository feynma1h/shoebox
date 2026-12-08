# Shoebox — architecture

Shoebox is a native iOS / iPadOS / macOS app for browsing photos and videos that live on
external storage (USB drives, SD cards, SSDs), with an Apple Photos–like experience.
It is a **viewer**: it never modifies, moves, deletes or uploads the user's files.

## Hard rules

1. **No data ever leaves the device.** No networking code of any kind: no URLSession, no
   Network.framework, no sockets, no WKWebView, no MapKit (map tiles are network), no
   analytics/crash SDKs, no third-party packages, no CloudKit/iCloud, no remote images.
   The macOS sandbox has no network entitlement — never add one.
2. **Read-only on the user's media.** Never write to, rename or delete anything inside a
   source folder. App-private caches (thumbnails, index) go in the app's own
   Caches / Application Support directory only.
3. No third-party dependencies. Apple frameworks only.
4. No share sheet / export / AirDrop features (they move data off device).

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

Drive I/O (enumeration, EXIF reads, image decodes) runs on dedicated Dispatch queues
(`DriveIO`), never on the main actor or the Swift cooperative pool.

## Signing

`Config/Signing.xcconfig` optionally includes `Config/Local.xcconfig`, which is git-ignored.
To run on a device, create it with your team:

```
DEVELOPMENT_TEAM = XXXXXXXXXX
```

## Build / test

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
- `SHOEBOX_DEBUG_TRACE=1` — prints the viewer's swipe-down dismissal and the grid's scrolling to
  standard output (`xcrun simctl launch --console-pty …` shows it), for scripted checks.
- `SHOEBOX_DEBUG_SLOW=<factor>` — stretches the swipe-down flight and spring-back, so a scripted
  touch can land in the middle of them.
- `SHOEBOX_DEBUG_LOAD_DELAY=<seconds>` — holds back the viewer's photo and poster loading, as a
  slow drive would.
- `SHOEBOX_DEBUG_ZOOM_AFTER=<seconds>` — zooms a photo as a double tap would, that long after it
  comes on screen.
- `SHOEBOX_DEBUG_DROP=current|all` with `SHOEBOX_DEBUG_DROP_AFTER=<seconds>` — takes the current
  item (or every item) away from an open viewer, as a file or drive disappearing would.
- `SHOEBOX_DEBUG_EDIT=<filename fragment>` — opens the photo editor on the first matching photo (full
  screen on iOS, its own window on macOS). With `SHOEBOX_DEBUG_EDIT_MODE=adjust|filters|crop`,
  `SHOEBOX_DEBUG_EDIT_TOOL=<adjustment, e.g. warmth>` and `SHOEBOX_DEBUG_EDIT_DEMO=1` (starts with a
  sample edit). See `Shoebox/Features/Editor/EditorDebugLaunch.swift`.
- macOS: `SHOEBOX_DEBUG_ACTIONS=right,info,dblclick@0.3:0.5,drag,click,esc,space` replays input
  events inside the app for scripted screenshots (see `Shoebox/Features/Viewer/ViewerDebugHooks.swift`).
