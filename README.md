# Finch

A macOS menu bar app that rotates your desktop wallpaper through **your own photos**.

Finch is for people who take photos and want to live with them: point it at your folders and
Photos albums, tick the ones you feel like today, and star the shots that turn out to be keepers.

- **Sources**: any number of folders (scanned recursively) and Photos albums.
- **Pick from the menu**: tick sources on and off; "Use Only" narrows to a single one, "All Sources" brings them all back.
- **Rotate or hold**: change every 1, 5, 15, 30 or 60 minutes or once a day, or pause on a photo you like.
- **Star**: star the wallpaper on screen. Starred photos are a source of their own.
- **Previous / Next**, and "Show in Finder" / "Show in Photos" for the current photo.
- **Unplugged drives**: a source on a missing volume is marked offline and comes back by itself.
  Finch never mounts a drive again after you eject it.
- Optional global shortcuts. English and 简体中文, following the system language.

Finch reads photos and never modifies, moves or deletes them. It has no network code of its own;
the only network use is Photos downloading originals that are stored only in iCloud, which you can
turn off in Settings → General.

## Requirements

macOS 14 or later.

## Build and run

Only the Swift toolchain is needed (Xcode Command Line Tools are enough).

```sh
./scripts/bundle.sh          # builds build/Finch.app
open build/Finch.app
```

`./scripts/dmg.sh` builds `build/Finch-<version>.dmg`. The app icon is drawn at build time by
`scripts/make-icon.swift`.

By default the app is ad-hoc signed. macOS ties the Photos permission to the signature, so an
ad-hoc build asks again after every rebuild. To avoid that, sign with a stable identity:

```sh
SIGN_ID="Apple Development: you@example.com (TEAMID)" ./scripts/bundle.sh
```

Builds you download are not notarized. On first launch, right-click the app and choose **Open**,
or allow it in System Settings → Privacy & Security.

## How it behaves

| Action | Result |
| --- | --- |
| Tick or untick a source | Affects the next pick only. The photo on screen stays. |
| Star | Stores a reference to the photo. Nothing is copied, and Photos' own Favorites are untouched. A starred file that is moved or renamed on the same volume stays starred. The menu bar icon turns into a star for a second when you use the shortcut. |
| Remove a source | Starred photos from it stay starred. No photo is ever deleted. |
| Pause | Holds the current photo, also across restarts. "Next" still works. |
| Resume | Starts one full interval. |
| Order | Shuffled without repeats: every photo is shown once before any is shown again. |
| Wake from sleep | At most one change; missed changes are not replayed. |
| Quit and relaunch | The same photo, and the countdown continues. If the time for a change passed while Finch was not running, it changes once. |
| Portrait photos | Skipped by default (Settings → General). |
| Photos stored only in iCloud | Downloaded when their turn comes. Turn this off in Settings → General. |
| Nothing usable | If every photo in the ticked sources is portrait, only in iCloud (with downloads off) or unavailable, the photo on screen stays and the menu says why. A file that is not a readable image counts as unavailable. "Next" looks at the sources again and retries. |
| A Photos album deleted in Photos | Marked "album deleted". Remove it in Settings → Sources. |
| Opening Finch twice | The second copy quits at once. |
| New photos in a folder | Found within about ten minutes, at the next change. Settings → Sources → Rescan finds them at once. |

State lives in `~/Library/Application Support/Finch/state.json`. Finch shows a local copy of each
photo, kept in `~/Library/Caches/Finch` (at most the last 20), so the wallpaper survives an unplugged drive.

## Known limitation: Spaces

macOS has no API to set the wallpaper on all Spaces. Finch sets it on the current Space and sets it
again each time you switch Space. A Space you have not visited for a while can show its old
wallpaper for a moment when you enter it. Using Finch also turns off "Show on all Spaces" in
System Settings → Wallpaper.

## Not included

Online wallpaper services, video wallpapers, image editing, RAW decoding, a thumbnail browser,
per-Space or per-display sources, a block list, an auto-updater.

## Development

```sh
swift run FinchCheck         # self-check of the core logic
```

End-to-end check. It drives the real app logic and **changes your wallpaper**, so use a scratch home
whose `state.json` lists a folder with at least two landscape photos:

```sh
mkdir -p /tmp/finch-test
echo '{"sources":[{"id":"11111111-1111-1111-1111-111111111111","kind":"folder","name":"test","path":"/path/to/photos","enabled":true}]}' > /tmp/finch-test/state.json
swift build && FINCH_HOME=/tmp/finch-test FINCH_SELFTEST=1 FINCH_SELFTEST_FOLDER=/path/to/photos .build/debug/Finch
```

`FINCH_DEBUG=1` traces decisions on stderr. `FINCH_HOME=<dir>` keeps state and cache in that directory.

Layout: `Sources/FinchCore` is the model, shuffle and persistence (no AppKit). `Sources/Finch` is the app:
`Coordinator` decides what is on screen, `Support` reads folders and Photos and sets the wallpaper,
`Menu` and `Settings` are the UI, `Hotkeys` wraps Carbon hot keys. There are no third-party dependencies.

## License

MIT. See [LICENSE](LICENSE).
