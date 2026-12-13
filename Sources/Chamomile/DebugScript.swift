import AppKit
import WebKit

/// Debug aid for exercising the UI without accessibility access.
/// CHMV_SCRIPT holds ";"-separated steps that run one after another:
///   open:<file.chm>        open a document (later steps act on the frontmost one)
///   topic:<path>           navigate to a topic ("/a.htm" or "other.chm::/a.htm")
///   search:<query>         type into the toolbar search field
///   find:<text>            show the find bar and search for text
///   findhide               close the find bar
///   index                  switch the sidebar to the Index tab
///   welcome                show the welcome window
///   wait:<seconds>         pause (default pause between steps is 1.5s)
///   snap:<out.png>         render the front window to a PNG (no screen capture needed)
///   quit
enum DebugScript {
    static func runIfRequested() -> Bool {
        guard let script = ProcessInfo.processInfo.environment["CHMV_SCRIPT"] else { return false }
        let steps = script.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        run(steps[...])
        return true
    }

    private static var front: BookWindowController? {
        (NSApp.orderedWindows.first { $0.windowController is BookWindowController }?.windowController as? BookWindowController)
            ?? (NSDocumentController.shared.documents.first as? ChmDocument)?.bookWindowController
    }

    private static func run(_ steps: ArraySlice<String>) {
        guard let step = steps.first else { return }
        let (cmd, arg) = split(step)
        var delay = 1.5
        switch cmd {
        case "open": AppDelegate.shared.open(URL(fileURLWithPath: arg)); delay = 3
        case "topic": front?.navigate(to: arg)
        case "search": front?.searchTopics(nil); front?.sidebar.debugSetQuery(arg); delay = 3
        case "find":
            let pb = NSPasteboard(name: .find)
            pb.clearContents()
            pb.setString(arg, forType: .string)
            front?.web.performFind(.showFindInterface)
            front?.web.performFind(.nextMatch)
        case "findhide": front?.web.performFind(.hideFindInterface)
        case "index": front?.sidebar.debugShowIndex()
        case "welcome": AppDelegate.shared.showWelcome()
        case "wait": delay = Double(arg) ?? 1
        case "snap":
            if let w = NSApp.orderedWindows.first(where: { $0.isVisible }) { snapshot(w, to: URL(fileURLWithPath: arg)) }
        case "quit": NSApp.terminate(nil)
        default: NSLog("unknown debug step \(step)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { run(steps.dropFirst()) }
    }

    private static func split(_ s: String) -> (String, String) {
        guard let i = s.firstIndex(of: ":") else { return (s, "") }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }

    private static func snapshot(_ w: NSWindow, to out: URL) {
        let root = w.contentView!.superview!
        let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
        root.cacheDisplay(in: root.bounds, to: rep)
        let base = NSImage(size: root.bounds.size)
        base.addRepresentation(rep)
        guard let web = (w.windowController as? BookWindowController)?.web.webView else { return write(base, to: out) }
        web.takeSnapshot(with: nil) { snap, _ in
            let composed = NSImage(size: root.bounds.size)
            composed.lockFocus()
            base.draw(in: root.bounds)
            snap?.draw(in: web.convert(web.bounds, to: root))
            composed.unlockFocus()
            write(composed, to: out)
        }
    }

    private static func write(_ img: NSImage, to url: URL) {
        guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}
