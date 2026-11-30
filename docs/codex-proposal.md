**Finch v1 should be a small, local photo rotator with one shared wallpaper selection and explicit limits around Spaces.**

**1. Scope**

Ship:

- Named collections containing multiple folders and/or Photos albums.
- Recursive folder scanning; JPEG, HEIC, PNG and TIFF; Live Photos use their still image.
- Multiple active collections, combined into one deduplicated shuffle pool.
- Next Photo, rotation every configurable N minutes, persistent Pause.
- Star/unstar the current photo; built-in Starred collection.
- Source availability indicators and recovery after reconnection.

**Not in v1:** RAW development, video wallpapers, image editing, subject-aware cropping, browsing grids, history, per-Space collections, independent display controls, cloud sync, online wallpaper services, automatic updater.

**2. Menu bar**

Choose **plain NSMenu**: native keyboard navigation, accessibility and checkmarks already cover these actions. A preview popover adds UI without satisfying another need.

Exact order:

1. `Finch — Paused` / `Finch — Next in 12 min` — disabled status.
2. `Current: filename / Photos title` — disabled.
3. `Next Photo` — disabled when no candidates.
4. `Star Photo` / `Unstar Photo`.
5. `Pause Rotation` / `Resume Rotation`.
6. Separator.
7. `Active Collections` submenu:
   - `Starred (count)` — checkmark when active.
   - Each named collection — checkmark, available-photo count, offline warning if applicable.
   - Separator.
   - `Manage Collections…`
8. Separator.
9. `Settings…`
10. `About Finch`
11. `Quit Finch`

Before setup, status says `Add a collection to begin`; unavailable current-photo actions are disabled.

**3. Settings**

Two sections:

- **Collections:** create, rename, delete; source list; Add Folders with multiple selection; Add Photos Albums; remove/reconnect source; availability and counts; Rescan. Deleting a collection never deletes photos.
- **General:** rotation interval, launch at login, Fit/Fill (default **Fit**, preserving people and birds), optional iCloud downloads, shortcut recorders, cache usage/clear-unused button.

**4. Interaction rules**

Collections are **multi-select**. Checked collections contribute their union; overlapping folder roots and repeated asset IDs contribute once. Selection changes affect the next pick without replacing the current photo. Zero checked collections means idle.

Starring records Finch’s current successfully applied photo identity, independently of its collection. Starred membership survives collection removal; it does not alter Photos’ own Favorites. Stars reference originals rather than importing permanent copies. Missing originals remain listed as unavailable.

Pause means **hold this selection indefinitely**, across restarts. Next remains available while paused. Resume starts a fresh full interval. Sleep produces no catch-up sequence. Removing the current star never advances immediately.

Offer optional global shortcuts for Next, Star and Pause, initially unassigned; report registration conflicts.

For `an external volume`, mark the source Offline, retain configuration and stars, and exclude its candidates. Retain the current rendered file locally. Continue with other available sources; otherwise hold and show `No available photos`. Resolve bookmarks/volume identity on remount rather than trusting the mount-path string; rescan automatically.

**5. Spaces**

Maintain one desired photo. Apply after selection, launch/wake, and a debounced `activeSpaceDidChangeNotification`, registered through **NSWorkspace’s notification center**. Reapply while paused, without selecting another photo. Apple documents that notification mechanism. [Apple](https://developer.apple.com/documentation/appkit/nsworkspace/activespacedidchangenotification)

This is **best-effort convergence as Spaces are visited**: inactive Spaces remain stale, switching may briefly expose their previous wallpaper, and Finch must stay running. Explain the observed conversion to per-Space configuration before first application. Do not edit Apple’s wallpaper store or automate Space switching.

Local findings: [macos-wallpaper](reference/macos-wallpaper/Sources/wallpaper/Wallpaper.swift:173), desktoppr and Spice call the per-screen API; no Space-change handlers were found. Wally’s snapshot is UI scaffolding; Plash has no implementation here. Wallper’s README claims Space-switch restoration, but provides no source to verify it.

**6. Architecture and delivery**

One Swift app: AppKit status menu, SwiftUI settings; collection store, folder/Photos adapters, shuffle scheduler, image renderer/cache, wallpaper coordinator. Serialize selection/application; perform decoding off-thread and wallpaper API calls on the main thread. [Apple](https://developer.apple.com/documentation/appkit/nsworkspace/setdesktopimageurl(_:for:options:))

Persist versioned Codable JSON atomically under Application Support: collection UUIDs, bookmarks, album/asset identifiers, stars, active IDs, interval, pause and current selection. Keep the scan index rebuildable.

Request PhotoKit authorization when adding the first album. Fetch its PHAssets; use `requestContentEditingInput`, then optional `fullSizeImageURL`. Return false from `canHandleAdjustmentData` to obtain rendered existing edits. Immediately create an orientation-correct, color-managed local derivative; never persist Photos’ supplied URL. [Apple](https://developer.apple.com/documentation/photos/phcontenteditinginput), [edit handling](https://developer.apple.com/documentation/photos/phcontenteditinginputrequestoptions/canhandleadjustmentdata)

Default iCloud downloading off; skip cloud-only assets. Opt-in enables network access with progress, cancellation and bounded prefetch. Observe Photos changes to invalidate derivatives. [Apple](https://developer.apple.com/documentation/photos/phcontenteditinginputrequestoptions/isnetworkaccessallowed)

Use unique derivative filenames, a bounded disposable cache, and a durable current file exempt from eviction.

Choose **unsandboxed** direct distribution, retaining explicit source selection and Photos privacy authorization. Developer ID, Hardened Runtime, notarized/stapled DMG; Homebrew cask via a project tap. [Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)

Write independently under MIT. Copy nothing from Spice, Wallper or Plash. Preserve MIT notices for reused permissive code; preserve Apache licensing/notices and identify modifications if borrowing desktoppr code.

**7. Top five risks**

1. Space timing and OS changes: qualify behavior; test both Spaces on supported macOS versions.
2. Photos denial, deletion and iCloud latency: skip safely; preserve current.
3. Offline/renamed volumes: bookmarks, availability state, reconnect.
4. Large libraries and photographic fidelity: incremental scans, bounded decoding, color/orientation checks.
5. Stale asynchronous work: cancel obsolete requests; commit current identity only after successful application.

No files changed. Runtime Space timing and photo fidelity remain untested.