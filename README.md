<p align="center">
  <img src="docs/welcome.png" width="560" alt="Chamomile welcome window">
</p>

<h1 align="center">Chamomile</h1>

<p align="center">A native, minimal viewer for Windows Compiled HTML Help (<code>.chm</code>) files on macOS,<br>with Quick Look previews in Finder.</p>

---

Plenty of software still ships its manuals and API references as `.chm` files, and on a Mac they are usually a dead end. Chamomile opens them in a regular Mac window with a contents sidebar, keyword index, full-text search, the standard find bar, tabs, and Quick Look. It has no dependencies, and it reads the files directly without extracting anything to disk.

![Browsing and searching a help file](docs/main-window.png)

## Features

- **Contents and Index.** The sidebar shows the table of contents, including sub-files that are `Merge`d into it. A keyword index appears when the book has one.
- **Full-text search** from the toolbar (⌥⌘F). Results are ranked, show highlighted snippets, and highlight the term on the opened page. Each book is indexed in the background the first time you search it, and the index is cached.
- **Find in page** (⌘F, ⌘G, ⇧⌘G, ⌘E) uses the standard macOS find bar.
- **Fits in on macOS.** The window uses a full-height sidebar, toolbar search, back and forward buttons, window tabs (Window ▸ Merge All Windows), zoom (⌘+ / ⌘− / ⌘0), and printing.
- **Welcome window** with your recent books, which appears when you start the app without a file. You can also continue reading where you left off, since Chamomile remembers the last topic of each book.
- **Quick Look**: press Space on a `.chm` in Finder to see its title, topic count and start page.
- **Handles old help files:**
  - Pages without a doctype render in quirks mode.
  - Legacy code pages (Shift-JIS, GBK, Big5, Windows-125x, …) are detected from the page or the book's language.
  - A small shim covers IE-only APIs such as `attachEvent`, `currentStyle`, and the HTML Help "Related Topics" control.
- **Links between help files** (`other.chm::/topic.htm`, `ms-its:`, `mk:@MSITStore:`) open sibling `.chm` files from the same folder.
- **Offline by design.** A content blocker stops every request that doesn't come from the help file itself, and web links open in your browser. You can turn off page scripts under View ▸ Allow Page Scripts.

<p align="center">
  <img src="docs/quick-look.png" width="640" alt="Quick Look preview of a .chm file">
</p>

## Install

Chamomile builds with the Xcode **Command Line Tools** alone, so the full Xcode isn't needed. It requires macOS 14 or later. The modern toolbar and the content scrolling under it need macOS 26 and an SDK to match.

```sh
git clone https://github.com/janispritzkau/chamomile.git
cd chamomile
./build.sh --install
```

`--install` copies `Chamomile.app` to `~/Applications`, registers it for `.chm` files, and enables the Quick Look extension. Without it, `./build.sh` only builds `build/Chamomile.app`. The app is signed ad hoc for local use.

## How it works

Everything that touches the file format lives in `ChmKit`, a plain Swift library:

- the ITSF/ITSP container,
- the LZX decompressor,
- the `#SYSTEM`/`#WINDOWS` metadata and the `.hhc`/`.hhk` sitemaps,
- text encodings,
- the SQLite FTS5 (trigram) search index.

The LZX decoder was checked against 7-Zip byte for byte. It decompresses all 1,880 files in a large multilingual test set (about 10 GB).

The app serves pages to `WKWebView` through a custom `chm://` URL scheme, so pages, styles and images come straight from the archive. The Quick Look extension is data-based: it renders the start page to standalone HTML, with styles inlined and images attached.

| Path | Contents |
| --- | --- |
| `Sources/ChmKit` | Container reader, LZX decoder, metadata and sitemap parsers, encodings, search index, Quick Look HTML builder |
| `Sources/Chamomile` | AppKit app: one `NSDocument` per book, sidebar, web view, find bar, SwiftUI welcome window |
| `Sources/ChmPreview` | Quick Look preview extension (`QLPreviewProvider`) |
| `Sources/chmtool` | Command-line tool for testing the parser |
| `Support` | Info.plists, entitlements, app icon (regenerate it with `swift Support/tools/make-icon.swift`) |

### chmtool

```sh
swift run -c release chmtool info file.chm             # title, language, entry points
swift run -c release chmtool ls file.chm               # list archive entries
swift run -c release chmtool cat file.chm /topic.htm   # print one entry
swift run -c release chmtool toc file.chm              # table of contents
swift run -c release chmtool verify ~/folder           # decompress every entry of every .chm in a folder
swift run -c release chmtool index file.chm "query"    # build the search index and query it
swift run -c release chmtool preview file.chm out/     # write the Quick Look HTML
```

### Scripted UI runs

For testing without accessibility permissions, the app runs a debug script from the `CHMV_SCRIPT` environment variable. Steps are separated by `;`:

```sh
open -a Chamomile --env "CHMV_SCRIPT=open:/path/book.chm;search:flange;wait:5;find:flange;wait:3;quit"
```

The steps are `open:`, `topic:`, `search:`, `find:`, `findhide`, `index`, `welcome`, `wait:`, `snap:<png>` and `quit`. See `Sources/Chamomile/DebugScript.swift` for details.

## License

[MIT](LICENSE)
