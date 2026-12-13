import AppKit
import WebKit

/// Debug aid: renders windows to PNG without needing screen capture.
/// Configured through CHMV_SNAPSHOT (fields separated by "|"), because AppKit
/// treats command-line arguments as documents to open:
///   CHMV_SNAPSHOT="book|<out.png>|<file.chm>|[topic]|[search query]"
///   CHMV_SNAPSHOT="welcome|<out.png>"
///   CHMV_SNAPSHOT="html|<out.png>|<file.html>"
enum Snapshot {
    static func runIfRequested() -> Bool {
        guard let spec = ProcessInfo.processInfo.environment["CHMV_SNAPSHOT"] else { return false }
        let a = ["", "--snapshot-" + spec.split(separator: "|", omittingEmptySubsequences: false).first!]
            + spec.split(separator: "|", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard a.count >= 3 else { return false }
        let out = URL(fileURLWithPath: a[2])
        switch a[1] {
        case "--snapshot-welcome":
            AppDelegate.shared.showWelcome()
            after(1.5) {
                let w = NSApp.windows.first { $0.isVisible }!
                write(viewImage(w.contentView!), to: out)
            }
        case "--snapshot-html":
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            let web = WKWebView(frame: w.contentView!.bounds)
            w.contentView = web
            w.orderFront(nil)
            let file = URL(fileURLWithPath: a[3])
            web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
            after(2.5) { web.takeSnapshot(with: nil) { img, _ in write(img!, to: out) } }
        default:
            let file = URL(fileURLWithPath: a[3])
            let topic = a.count > 4 && !a[4].isEmpty ? a[4] : nil
            let query = a.count > 5 && !a[5].isEmpty ? a[5] : nil
            AppDelegate.shared.open(file, topic: topic)
            after(2.5) {
                guard let doc = NSDocumentController.shared.documents.first as? ChmDocument,
                      let wc = doc.bookWindowController else { exit(1) }
                if let query { wc.searchTopics(nil); wc.sidebar.debugSetQuery(query) }
                after(query == nil ? 0.5 : 9) { capture(wc, to: out) }
            }
        }
        return true
    }

    private static func after(_ s: Double, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f)
    }

    private static func viewImage(_ v: NSView) -> NSImage {
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        let img = NSImage(size: v.bounds.size)
        img.addRepresentation(rep)
        return img
    }

    private static func capture(_ wc: BookWindowController, to out: URL) {
        let root = wc.window!.contentView!.superview!
        let base = viewImage(root)
        let web = wc.web.webView!
        web.takeSnapshot(with: nil) { snap, _ in
            let composed = NSImage(size: root.bounds.size)
            composed.lockFocus()
            NSColor.windowBackgroundColor.setFill()
            root.bounds.fill()
            base.draw(in: root.bounds)
            if let snap {
                let r = web.convert(web.bounds, to: root)
                snap.draw(in: r)
            }
            composed.unlockFocus()
            write(composed, to: out)
        }
    }

    private static func write(_ img: NSImage, to url: URL) {
        let tiff = img.tiffRepresentation!
        let png = NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
        try? png.write(to: url)
        exit(0)
    }
}
