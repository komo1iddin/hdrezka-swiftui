# HDrezka SwiftUI — Roadmap

Personal fork of [voidboost/hdrezka-swiftui](https://github.com/voidboost/hdrezka-swiftui) with three goals:

1. **Polish the macOS app** — fix HIG issues, native-feel regressions, and threading bugs found in the initial audit.
2. **Port to iOS** for personal sideloading — no App Store distribution.
3. **Keep both platforms building from one codebase**, using `#if os(macOS)` / `#if os(iOS)` where implementations must diverge.

Everything below reflects the state after the initial audit pass. Nothing here is a promise — it's a working plan, revisited every session.

---

## Legend

- ✅ Done
- 🚧 In progress
- ⏳ Planned
- ⚪ Nice-to-have (may skip)

---

## Phase A — macOS audit fixes

The [macos-expert](https://github.com/anthropics/claude-agents) audit surfaced 19 findings. Priorities were merged into this plan.

### Done

| # | Fix | Files touched |
|---|---|---|
| ✅ 10 | (skipped — Downloader Combine refactor deferred to iOS work) | — |
| ✅ 11 | `DispatchWorkItem` debounce → `.task(id:)` | `SettingsView.swift` |
| ✅ 12 | Combine `.sink` in `ContentView` → `.task { for try await }` | `ContentView.swift` |
| ✅ 14 | Restore main window state (dropped `.restorationBehavior(.disabled)` on primary WindowGroup) | `HDrezkaApp.swift` |
| ✅ 15 | `NSWindow.allowsAutomaticWindowTabbing = false` removed | `HDrezkaApp.swift` |
| ✅ 16 | `.dialogSeverity(.critical)` removed from sign-out confirmation | `ContentView.swift` |
| ✅ 17 | Bookmark delete button gets `role: .destructive` | `BookmarksView.swift` |
| ✅ 18 | Multiple `.sheet(isPresented:)` on one view → `ActiveSheet` enum + single `sheet(item:)` (backward-compatible bindings) | `AppState.swift`, `ContentView.swift` |
| ✅ 19 | `.snow` default flipped from `true` → `false` (opt-in) | `Defaults.swift` |
| ✅ — | Settings rewritten to native macOS `TabView` + `Form(.grouped)` + `LabeledContent` per HIG | `SettingsView.swift`, `Localizable.xcstrings` |
| ✅ — | Firebase runtime-guarded when `GoogleService-Info.plist` is a placeholder | `HDrezkaApp.swift` |
| ✅ — | Alamofire `Session` moved off `.main` queue; SwiftSoup HTML parsing no longer blocks the UI thread | `Container.swift` |
| ✅ — | `Theme` gains `nsAppearance`; `NSApp.appearance` is synced on change so window chrome updates immediately | `Theme.swift`, `HDrezkaApp.swift` |
| ✅ — | Site Mirror row no longer shows a duplicated "Mirror" label (`.labelsHidden()` on the field) | `SettingsView.swift` |

### Planned (still on the macOS list)

| # | Fix | Notes |
|---|-----|-------|
| ⏳ 1 | `SettingsView` — validate the new HIG layout end-to-end on real device sizes | Cosmetic sweep; small |
| ⏳ 2 | **Player → `AVPlayerView` / `AVPlayerViewController`** instead of raw `AVPlayerLayer` + custom overlays | Restores native PiP, AirPlay picker, subtitle/audio track menu, Now Playing, keyboard shortcuts. ~1 day. See "Phase C" for a shared implementation. |
| ⏳ 3 | Restore standard command groups | Selectively re-add `.systemServices`, `.sidebar`, `.toolbar`, `.windowList`, `.singleWindowList`. Only the ones that actually break native affordances. |
| ⏳ 4 | Firebase Analytics consent UI | Add opt-out to the disclaimer alert (`Send anonymous analytics`). Persist to `Defaults`. |
| ⏳ 5 | `NSAllowsArbitraryLoads = true` — narrow to `NSAllowsArbitraryLoadsInWebContent` only where mirror rotation requires it | Requires per-request domain override; may not be worth the churn. |
| ⏳ 6 | Ship via **notarized DMG** with Developer ID instead of `sudo xattr -dr com.apple.quarantine` instructions | Fastlane script or `notarytool` in a GitHub Action. |
| ⚪ 7 | Add context menus to card views (Open in New Window / Play / Add to Bookmarks / Download / Copy Link) | Nice-to-have; ~1 day |
| ⚪ 8 | Add card-level keyboard shortcuts (⌘O open, ↵ play) | Ties into #7 |
| ⚪ 9 | `Downloader` refactor Combine → async/await + `AsyncStream` + actor | Big surgery, low incremental value given iOS work is a full rewrite. Consider only if the Combine chains keep leaking bugs. |
| ⚪ 13 | Reconsider `hideMainWindow` option — feels un-Mac even opt-in | Cosmetic |

---

## Phase B — iOS-ready refactor

Preparatory work: no iOS build target yet, but the code shape stops assuming macOS.

### Done

| # | Sequence | Files touched |
|---|---|---|
| ✅ 1 | **Wrap Sparkle** in `#if os(macOS)` — imports, delegate extension, `updaterController`, `UpdateButton`, `SettingsView`'s `updater:` param, `UpdatesSettingsTab` | `HDrezkaApp.swift`, `SettingsView.swift`, `UpdateButton.swift` |
| ✅ 2 | **Downloader split** — old `Downloader` class → `MacDownloader`; new `Downloader.swift` is a typealias to the platform impl; `IOSDownloader.swift` skeleton added | `Core/Downloader.swift`, `Core/MacDownloader.swift`, `Core/IOSDownloader.swift` |
| ✅ 3 | **iOS Downloader implementation** — full URLSession background session, multi-URL fallback, pause/resume via resumeData, HDrezka User-Agent + cookies, `PersistedDownload` SwiftData model for relaunch rehydration, auto-advance to next episode, `URLError → Aria2ErrorCode` mapping to reuse existing localized strings, `StatusResult` gains a memberwise init so `Download.progress` and `DownloadsView` keep working unchanged | `Core/IOSDownloader.swift`, `Domain/Entities/Aria2.swift`, `Domain/Entities/PersistedDownload.swift`, `Core/Container.swift` |
| ✅ 4 | **iOS build target lands** — `SUPPORTED_PLATFORMS = iphoneos iphonesimulator macosx`, `TARGETED_DEVICE_FAMILY = 1,2`, Sparkle gets `platformFilters=(macos,)`, LicensesList adds `.iOS(.v17)`, sandbox/entitlements settings SDK-scoped, AppDelegate split (macOS `NSApplicationDelegate` keeps Sparkle wiring; iOS `UIApplicationDelegate` handles background URLSession completion). `HDrezkaApp` body forked so iOS renders an `IOSPlaceholderView` until Sequence 5. Cross-platform typealiases `PlatformFont/PlatformColor` land in `Utils.swift`. `Const.deviceUUID` and `Const.userAgent` gain iOS branches. Presentations + AppKit-touching utils wrapped `#if os(macOS)`. Both destinations build clean. | `project.pbxproj`, `HDrezkaApp.swift`, `Core/*`, `Utils/*`, `Presentations/**` |

### Planned

| # | Sequence | Effort | Files |
|---|-----|--------|-------|
| ⏳ 5 | **iOS UI port** — rebuild the presentation layer for iOS: navigation via `NavigationStack` + `TabView(.sidebarAdaptable)` (iPhone tabs + iPad sidebar for free), replace `NSWorkspace` app-open calls with `UIApplication.shared.open` variants, port comment attributed text using the new `PlatformFont/PlatformColor` shims, drop `.onHover`/`.onContinuousHover` in favor of `.hoverEffect()` + press states, iOS AboutSheet replacing `NSApp.orderFrontStandardAboutPanel`, wrap the in-app Settings in a `NavigationStack` destination instead of the macOS `Settings` scene. | 2–3 days | `Presentations/**`, `Utils/*`, `HDrezkaApp.swift` |
| ⏳ 6 | **Scene / navigation restructure** — `MenuBarExtra` (Downloads UI) becomes a tab or drawer on iOS; `Settings` scene → in-app `NavigationStack` destination; secondary `Window(...)` scenes (player, image viewer, licenses) → `.fullScreenCover` on iPhone / independent `WindowGroup` on iPadOS 16+; strip `.commands` on iOS. | 3 days | `HDrezkaApp.swift`, `ContentView.swift`, all `Sheets/*` |
| ⏳ 7 | **Player: `AVPlayerViewController` for iOS** (and the macOS `AVPlayerView` rewrite from Phase A #2). Wrapped via `UIViewControllerRepresentable` on iOS. Free PiP / AirPlay / subtitle menu / Now Playing. | 1–2 days | `Player/PlayerView.swift`, `Player/CustomAVPlayerView.swift` (rename + split) |
| ⏳ 8 | **External players/downloaders filter** — iOS supports Infuse and VLC via URL schemes; drop IINA / MPV / Folx / Motrix from the iOS list. | 0.5 day | `Domain/Entities/ExternalPlayers.swift`, `Domain/Entities/ExternalDownloaders.swift`, `Sheets/OpenExternalPlayerSheetView.swift`, `Sheets/DownloadSheetView.swift` |
| ⏳ 9 | **iOS polish** — Dynamic Type audit, `.sensoryFeedback` where appropriate, iPad pointer effects, landscape/portrait handling, launch screen, iOS app icon set. | 2–3 days | Various |
| ⏳ 10 | **Accessibility pass** — VoiceOver labels for icon-only buttons in the player, correct accessibility grouping on cards, adjustable elements. | 1 day | Player components, Card views |

**Rough total remaining for a working iPhone/iPad build: ~2 weeks of focused work.**

---

## Phase C — Cross-cutting cleanups

Independent of platform, worth doing while the code is being touched anyway.

| # | Item | Reason |
|---|------|--------|
| ⚪ 11 | Migrate Combine `.sink` chains in views to `.task { for try await }` | Modern async; simpler cancellation; kills the `Set<AnyCancellable>` pattern. Do it as a side-effect of touching each view for iOS. |
| ⚪ 12 | Replace `withAnimation` inside `.sink` receiveValue with `.animation(_:value:)` on the observed state | Small; safer diffing. |
| ⚪ 13 | Split `DetailsView.swift` (1333 lines) into feature-scoped subviews | Currently the largest file; body diffing pays for the extraction. |
| ⚪ 14 | Adopt `LocalizedStringResource` for user-facing strings (iOS 16+, macOS 13+) | Better tooling than raw `String(localized:)`. |
| ⚪ 15 | CI on GitHub Actions — `xcodebuild -destination "platform=macOS"` + `platform=iOS Simulator` build matrix | Catches platform regressions without opening Xcode. |

---

## Non-goals

- **App Store distribution.** This is a personal sideload target. TestFlight / MAS review would reject the app anyway.
- **iPadOS-first UI.** iPhone parity is enough; iPad picks up sidebar and split view for free via `TabView(.sidebarAdaptable)`.
- **CarPlay / tvOS / watchOS / visionOS.**
- **Rewriting Domain/Data layer.** Alamofire + SwiftSoup + Combine works; the churn cost isn't paid back.

---

## Distribution plan (iOS sideload)

1. Free Apple ID → 7-day certificate, or paid Developer Program → 1-year.
2. Build `.ipa` locally via Xcode Archive → export as `Development` (ad hoc) profile.
3. Install with [Sideloadly](https://sideloadly.io/) or [AltStore](https://altstore.io/) using the same Apple ID.
4. Refresh weekly (free) or yearly (paid) when the certificate expires.

No jailbreak required. Aria2 is not shipped in the iOS binary — the URLSession Downloader does the work under iOS AMFI constraints.

---

## Progress checkpoints

| Checkpoint | State | Commit |
|------------|-------|--------|
| macOS audit fixes (10–19) + Settings HIG rewrite | ✅ | `cab8624` |
| Sparkle wrapped + Downloader split (Seq 1+2) | ✅ | `6ceae56` |
| iOS Downloader implemented (Seq 3) | ✅ | `8b980a0` |
| iOS build target lands (Seq 4) | ✅ | `5d933c8` |
| iOS UI port (Seq 5) | ⏳ | — |
| Player rewrite for iOS + macOS `AVPlayerView` | ⏳ | — |
| First iPhone install via Sideloadly | 🎯 | — |
