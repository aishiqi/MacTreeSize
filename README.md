# MacTreeSize

A native macOS app (Swift, AppKit) that shows what takes up space in a folder and helps you clean it up.

**[Download](https://github.com/aishiqi/MacTreeSize/releases/latest/download/MacTreeSize.zip)** for macOS 13 or later, or see the **[home page](https://aishiqi.github.io/MacTreeSize/)**.

![Folder tree sorted by size, with a map of folder sizes](Screenshot/screenshot1.png)

![List of the largest files](Screenshot/screenshot2.png)

## Build

Needs Xcode; runs on macOS 13 or later.

    scripts/build-app.sh          # creates build/MacTreeSize.app
    swift test                    # tests the scan engine on temporary folders

`scripts/release.sh` builds the signed and notarized download; it needs a paid Apple Developer account.

For Full Disk Access to survive rebuilds, sign with your own certificate; see `scripts/build-app.sh`.
Move the app to /Applications to get "Scan with MacTreeSize" in Finder's context menu (under Services).

## How scanning works

- **Full scan:** reads all folders on several threads; sizes grow while it runs.
- **Partial scan:** "Rescan This Folder" empties one folder in the tree and reads it again, filling in live.
- **Incremental scan:** "Refresh Changes" re-reads only folders that macOS (FSEvents) reports as changed.
  Finished scans are saved, so opening a folder again shows it at once and then reads only the changes.
  If the saved scan is over 30 days old, or cannot be matched to the change log, everything is read again.

Saved scans are in `~/Library/Application Support/MacTreeSize/Scans`. They contain file names and sizes,
never contents. Settings lists them and can delete single ones or all.

## Language

The app is in English and Simplified Chinese. It follows the system unless you choose a language in
Settings. Interface text goes through `L("English text")`; its translation belongs in
`Resources/zh-Hans.lproj/Localizable.strings`, and a unit test reports any that are missing.

## Code

- `Sources/TreeSizeCore`: scanning and analysis, without UI. `ScanSession` is the entry point. The tree
  changes only on the main thread, and never while `ScanSession.analyze` reads it in the background.
- `Sources/MacTreeSize`: the app. `MainWindowController` is split into layout, `+Scanning` and `+Items`.
- `Resources`: Info.plist, icon, and the Simplified Chinese translation.
- `docs`: the home page, served by GitHub Pages.
