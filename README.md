# nomd-mac

A lightweight, zero-dependency native macOS desktop wrapper for [nomd](https://nomd.dev) (~450 KB), built with Swift, AppKit, and `WKWebView`.

## Features

- Native macOS `NSDocument` windows with proxy icons, window tabs, and unsaved-changes prompts
- In-place saving (`⌘S`), Save As (`⇧⌘S`), Open Recent, Revert to Saved, and Reveal in Finder (`⇧⌘R`)
- Drag-and-drop `.md` files onto any window or the Dock icon
- Bundled copy of `nomd`'s single-file editor (`web/index.html`) — works completely offline
- Declares Markdown file associations (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`, `.mdtxt`, `.mdtext`) so you can set `nomd` as your default `.md` app

## Building & Installing

Requires macOS 13+ with Xcode Command Line Tools (`swiftc`).

```bash
./build.sh            # builds build/nomd.app
./build.sh --install  # builds and installs to /Applications/nomd.app
```

Other flags:
- `./build.sh --sync` — copies the latest `index.html` and `nomd.png` from a sibling `../nomd` repo before building
- `./build.sh --universal` — builds a universal (`arm64` + `x86_64`) binary

## Setting `nomd` as your default app for `.md` files

1. Run `./build.sh --install` (or drag `build/nomd.app` into `/Applications`).
2. Right-click any `.md` file in Finder and choose **Get Info** (`⌘I`).
3. Expand **Open with:**, choose **nomd**, and click **Change All…**.

## License

MIT — see [LICENSE](LICENSE). © 2026 Parker Caldwell
