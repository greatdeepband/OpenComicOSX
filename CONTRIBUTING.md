# Contributing

Bug reports and pull requests are welcome. For a bug, please say which macOS version and file format, and attach a sample file if it's about opening one.

## Building and testing

You need macOS 14 or later and Swift 5.10 or later.

- `swift test` runs the tests. They use temporary folders and never touch your real library.
- `./build_app.sh` builds `build/Open Comic Preview.app`, which keeps its own settings and caches.
- `DRIVER=1 ./build_app.sh` builds `build/OpenComicDriver.app`, which runs a script of clicks, keys and screenshots in a window that stays in the background. The commands are listed in `Sources/DC/Debug/UIDriver.swift`.

Tests don't prove the reader feels right. After changing it, try all four layouts in the app.

`OC_LOG=1` in the environment makes a release build write its log to `/tmp/dc_debug.log`.

## How the code is laid out

**`Sources/DC/Reader`**

- `ReaderCamera` holds all the geometry: which pages are where, zoom, swipes, easing. It knows nothing about views, so it's the place to test layout behaviour.
- `ReaderModel` is the state of an open comic and every command on it. It saves the reading position.
- `ReaderCanvas` is one window-sized Metal view. It draws when something changes and otherwise does nothing. `ReaderCanvas+Input` turns mouse, trackpad and keys into commands.
- `PageTextures` decodes pages off the main thread into GPU textures, within a memory budget, plus a small preview of every page.
- `PanelDetector` finds panels. When it isn't sure, it returns none and the reader shows the whole page.

**`Sources/DC/Stickers`** cuts figures out with Vision, one panel at a time, and keeps the collection.

**`Sources/DC/Library`** is the library window: galleries, covers, search, compression.

**`Sources/DC/Models`** opens files and remembers reading positions.

## Things that look odd but matter

- `TitleBarKeeper` in `ReaderCanvas`: hiding the library's toolbar also hides the window buttons, so the title bar is kept and emptied instead.
- The canvas counts fingers from touch events. Asking a scroll event for its touches raises an exception if a mouse utility created it.
- During a window resize the canvas draws inside the resize transaction. Without that the page lags behind the window edge.
- PDFKit isn't thread-safe. All of it goes through `PDFKitGate`.
- Archives are checked before anything is unpacked: entry count, declared size, and paths that would escape the folder. Keep those checks when adding formats.
- RAR and 7z entries are extracted by number, not by name, because `unar` reads brackets in names as wildcards.

## Style

Comments say why, not what. Prefer changing an existing file to adding one, and don't add settings for choices the app can make well.

By contributing you agree that your work is released under the MIT license.
