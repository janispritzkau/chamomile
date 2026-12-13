# CHM Viewer

A small native macOS viewer for Compiled HTML Help (`.chm`) files, with a Quick Look extension.

- Reads CHM files directly. The container and LZX decompression are implemented in Swift (`Sources/ChmKit`), so there are no third-party dependencies.
- Pages are served to WKWebView through a `chm://<book>/<path>` URL scheme; nothing is extracted to disk.
  Pages without a doctype render in quirks mode, declared charsets are honoured, and the book's language (LCID) supplies the fallback encoding.
- Contents sidebar (including `Merge`d sub-files), keyword index (`.hhk`) and full-text search.
  Search uses an SQLite FTS5 trigram index cached in `~/Library/Caches/local.chmviewer/SearchIndex`.
- Links between help files (`other.chm::/topic.htm`, `ms-its:`, `mk:@MSITStore:`) resolve case-insensitively against the same folder.
- Offline by design: a content blocker stops every non-`chm:` subresource, and web links open in the default browser.
  Page scripts can be turned off under View ▸ Allow Page Scripts.
- When launched directly, the app shows a welcome window with recently opened files.
- The Quick Look extension shows the book title and its default topic, with styles inlined and images attached.

## Build

Only the Command Line Tools are needed (no Xcode):

```sh
./build.sh            # builds and ad-hoc signs build/CHM Viewer.app
./build.sh --install  # also copies it to ~/Applications and registers the app + Quick Look extension
```

`chmtool` is a command-line test tool for the parser:

```sh
swift run -c release chmtool info file.chm
swift run -c release chmtool toc file.chm
swift run -c release chmtool verify ~/path/to/folder   # decompresses every entry of every CHM in the folder
swift run -c release chmtool index file.chm "query"
swift run -c release chmtool preview file.chm out-dir  # writes the Quick Look HTML
```

To render the app's own window to a PNG without screen capture (useful when testing headless), set `CHMV_SNAPSHOT="book|out.png|file.chm|[topic]|[query]"`, `"welcome|out.png"` or `"html|out.png|file.html"`, then run `build/CHM Viewer.app/Contents/MacOS/ChmViewer`.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/ChmKit` | ITSF/ITSP reader, LZX decoder, `#SYSTEM`/`#WINDOWS`, sitemap (`.hhc`/`.hhk`) parser, encodings, search index, Quick Look HTML builder |
| `Sources/ChmViewer` | AppKit app: NSDocument per file, split view with the sidebar and a WKWebView, welcome window (SwiftUI) |
| `Sources/ChmPreview` | Data-based Quick Look preview extension (`QLPreviewProvider`) |
| `Sources/chmtool` | Command-line test tool |
| `Support` | Info.plists, entitlements, app icon (`tools/make-icon.swift` regenerates it) |
