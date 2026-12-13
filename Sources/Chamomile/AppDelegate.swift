import AppKit
import ChmKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: AppDelegate!
    private var welcome: WelcomeWindowController?
    private let recentMenu = NSMenu(title: "Open Recent")
    /// Documents requested but not yet open (Finder "open" events arrive before they finish loading).
    private var pendingOpens = 0

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        WebSetup.compileRules()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
        if DebugScript.runIfRequested() { return }
        // Give Finder "open" events and window restoration a moment before deciding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, Preferences.showWelcomeOnLaunch, self.pendingOpens == 0,
                  NSDocumentController.shared.documents.isEmpty else { return }
            self.showWelcome()
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome() }
        return true
    }

    @objc private func windowWillClose(_ n: Notification) {
        // When the last help window closes, bring back the welcome window.
        guard let w = n.object as? NSWindow, w.windowController is BookWindowController else { return }
        DispatchQueue.main.async { [weak self] in
            if NSDocumentController.shared.documents.isEmpty, !NSApp.windows.contains(where: { $0.isVisible && $0.windowController is BookWindowController }) {
                self?.showWelcome()
            }
        }
    }

    @objc func showWelcome(_ sender: Any? = nil) {
        if welcome == nil { welcome = WelcomeWindowController() }
        welcome?.present()
    }

    func hideWelcome() { welcome?.close() }

    func open(_ url: URL, topic: String? = nil) {
        pendingOpens += 1
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] doc, _, error in
            self?.pendingOpens -= 1
            if let error {
                NSApp.presentError(error)
                return
            }
            self?.hideWelcome()
            if let topic, let doc = doc as? ChmDocument { doc.bookWindowController?.navigate(to: topic) }
        }
    }

    // Documents opened via File ▸ Open / Finder also dismiss the welcome window.
    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls { open(u) }
    }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            i.tag = tag
            menu.addItem(i)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }

        let appName = "Chamomile"
        let app = submenu(appName)
        add(app, "About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        app.addItem(services)
        app.addItem(.separator())
        add(app, "Hide \(appName)", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "Open…", #selector(NSDocumentController.openDocument(_:)), "o")
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        file.addItem(recentItem)
        add(file, "Welcome Window", #selector(showWelcome(_:)), "1", [.command, .shift], target: self)
        file.addItem(.separator())
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        add(file, "Show in Finder", #selector(BookWindowController.revealInFinder(_:)), "r", [.command, .option])
        file.addItem(.separator())
        add(file, "Print…", #selector(BookWindowController.printDocument(_:)), "p")

        let edit = submenu("Edit")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        let find = NSMenu(title: "Find")
        findItem.submenu = find
        edit.addItem(findItem)
        add(find, "Find…", #selector(BookWindowController.findAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue)
        add(find, "Find Next", #selector(BookWindowController.findAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue)
        add(find, "Find Previous", #selector(BookWindowController.findAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue)
        add(find, "Use Selection for Find", #selector(BookWindowController.findAction(_:)), "e", tag: NSTextFinder.Action.setSearchString.rawValue)
        find.addItem(.separator())
        add(find, "Search Topics…", #selector(BookWindowController.searchTopics(_:)), "f", [.command, .option])

        let view = submenu("View")
        add(view, "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
        view.addItem(.separator())
        add(view, "Actual Size", #selector(BookWindowController.actualSizePage(_:)), "0")
        add(view, "Zoom In", #selector(BookWindowController.zoomInPage(_:)), "+")
        add(view, "Zoom Out", #selector(BookWindowController.zoomOutPage(_:)), "-")
        view.addItem(.separator())
        add(view, "Allow Page Scripts", #selector(BookWindowController.toggleScripts(_:)))
        view.addItem(.separator())
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let go = submenu("Go")
        add(go, "Back", #selector(BookWindowController.goBack(_:)), "[")
        add(go, "Forward", #selector(BookWindowController.goForward(_:)), "]")
        add(go, "Home", #selector(BookWindowController.goHome(_:)), "h", [.command, .shift])

        let window = submenu("Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        add(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = window
        return main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs
        for u in urls {
            let i = NSMenuItem(title: u.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = u
            let icon = NSWorkspace.shared.icon(forFile: u.path)
            icon.size = NSSize(width: 16, height: 16)
            i.image = icon
            i.toolTip = u.path
            menu.addItem(i)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        menu.addItem(clear)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { open(u) }
    }
}
