# Open Comic

A native comic reader for the Mac. Fast with big libraries, sharp on every screen, and out of the way while you read.

Opens CBZ, CBR, CB7, CBT and PDF. Free and open source.

## Install

You need a Mac with Apple silicon and macOS 14 or later.

Download `OpenComic-<version>.zip` from the [latest release](https://github.com/greatdeepband/OpenComicOSX/releases/latest), unzip it, and move `OpenComic.app` to Applications. The app is signed and notarized by Apple, so it opens like any other.

With Homebrew:

```bash
brew tap greatdeepband/open-comic https://github.com/greatdeepband/OpenComicOSX
brew install --cask open-comic
```

Recent versions of Homebrew first ask you to trust a new tap, and print the command for it.

Everything needed to open CBR and CB7 files is included.

## Reading

- **Four layouts:** one page, two pages, scrolling, and scrolling in two columns. Two-page layouts keep the cover alone, so facing pages face each other as they do in print.
- **Panel by panel:** press G and step through the page one panel at a time, with the rest dimmed. Double-click zooms to the panel under the pointer.
- **Stickers:** press X and click a character to cut it out of the page, like lifting a subject in Photos. Copy it, save it, drag it into another app, or keep it in your sticker collection. It all happens on your Mac.
- **Magnifier:** hold the mouse button down. Scroll while holding to change its power.
- **Sharp lettering:** pages are resampled for your screen, not just shrunk, so small text stays readable.
- **Yellowed paper** in old scans can be turned back to white.
- **Right to left** for manga, remembered for the whole folder.
- Each comic remembers its page, layout, direction and bookmarks. At the end, the next issue is one key away.

### Keys

| | |
|---|---|
| ← → | Turn the page |
| Space, ⇧ Space | Read on, go back |
| ↑ ↓ | Scroll, or turn the page |
| 1 2 3 4 | One page, two pages, scroll, scroll in two |
| G | Panel by panel |
| X | Cut out a sticker |
| P | All pages |
| B | Bookmark |
| R | Reading direction |
| + − 0 | Zoom in, out, reset |
| Q E | Previous and next comic |
| F | Full screen |
| Esc | Back |
| ? | Show all of this in the app |

On a trackpad, swipe to turn pages, pinch to zoom, and swipe with three fingers to change comic.

## Library

- **Drop in files or folders.** A folder becomes a gallery, and new comics that appear in it are picked up by themselves. Your files stay where they are.
- **Home** shows the comic you're in the middle of, the next issue of each series you follow, and what was added lately.
- **Search** the whole library or one gallery as you type: "batman 3" finds *Batman #003*.
- **Group by series**, sort, filter by unread or finished, and resize the covers. File names are read as series, number and year.
- **Keyboard:** arrows move, Return opens, Space gives a quick look, and typing a few letters jumps to a title.
- **Undo** works for everything you do to galleries. Removing a comic never touches the file.
- **Compress** CBZ files to save space. Pages keep their full resolution and are saved as AVIF, which some other comic apps can't open. You see the expected saving first, and the originals go to the Trash.

## Building

```bash
swift test           # the tests
./build_app.sh       # builds "build/Open Comic Preview.app"
```

The preview build has its own settings and caches, so it can run beside an installed copy without touching its library. On first launch it copies the installed app's list of comics. `SHIPPING_ID=1 ./build_app.sh` builds with the real identity. See [CONTRIBUTING.md](CONTRIBUTING.md) for how the code is laid out.

## License

[MIT](LICENSE). The app includes `unar` and `lsar` from [The Unarchiver](https://theunarchiver.com/command-line) (LGPL-2.1) and [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) (MIT). Details are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
