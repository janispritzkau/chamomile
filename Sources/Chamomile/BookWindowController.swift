import AppKit
import ChmKit

private extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("back")
    static let forward = NSToolbarItem.Identifier("forward")
    static let search = NSToolbarItem.Identifier("search")
}

final class BookWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, NSToolbarItemValidation, NSMenuItemValidation, NSSearchFieldDelegate {
    let sidebar: SidebarViewController
    let web: WebViewController
    private let split = NSSplitViewController()
    private var book: ChmBook
    private var canGoObservations: [NSKeyValueObservation] = []
    private var searchItem: NSSearchToolbarItem?

    init(document: ChmDocument) {
        book = document.book
        sidebar = SidebarViewController(book: document.book, session: document.session)
        web = WebViewController(book: document.book, bookID: document.bookID)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 640, height: 400)
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "book"
        super.init(window: window)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 460
        sidebarItem.canCollapse = true
        split.addSplitViewItem(sidebarItem)
        let contentItem = NSSplitViewItem(viewController: web)
        contentItem.minimumThickness = 360
        split.addSplitViewItem(contentItem)
        split.splitView.autosaveName = "BookSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1180, height: 820))

        let toolbar = NSToolbar(identifier: "BookToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.delegate = self
        window.setFrameAutosaveName("BookWindow")
        if !window.setFrameUsingName("BookWindow") { window.center() }

        sidebar.onSelectPath = { [weak self] path, term in
            self?.web.pendingHighlight = term
            self?.web.load(path: path)
        }
        web.onNavigate = { [weak self] path, title in self?.didNavigate(path: path, title: title) }
        web.onMissingFile = { [weak self] link in self?.showMissing(link) }
        _ = web.view
        canGoObservations = [
            web.webView.observe(\.canGoBack) { [weak self] _, _ in self?.window?.toolbar?.validateVisibleItems() },
            web.webView.observe(\.canGoForward) { [weak self] _, _ in self?.window?.toolbar?.validateVisibleItems() },
        ]

        let start = Preferences.lastTopic(for: book.url).flatMap { CrossLink($0) != nil || book.archive.contains(ChmBook.stripFragment($0)) ? $0 : nil }
            ?? book.defaultTopic
        if let start { web.load(path: start) }
        window.initialFirstResponder = web.webView
    }

    required init?(coder: NSCoder) { fatalError() }

    private func didNavigate(path: String, title: String?) {
        sidebar.reveal(path: path)
        let t = (title?.isEmpty == false ? title : nil) ?? (path as NSString).lastPathComponent
        window?.subtitle = t == window?.title ? "" : t
        Preferences.setLastTopic(path, for: book.url)
    }

    func navigate(to path: String) { web.load(path: path) }

    private func showMissing(_ link: CrossLink) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "“\(link.fileName)” wasn’t found"
        alert.informativeText = "This topic is in another help file that should be in the same folder as “\(book.url.lastPathComponent)”."
        alert.beginSheetModal(for: window)
    }

    // MARK: Actions (reached through the responder chain)

    @objc func goBack(_ sender: Any?) { web.webView.goBack() }
    @objc func goForward(_ sender: Any?) { web.webView.goForward() }
    @objc func goHome(_ sender: Any?) { if let d = book.defaultTopic { web.load(path: d) } }
    @objc func findAction(_ sender: Any?) {
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        web.performFind(NSTextFinder.Action(rawValue: tag) ?? .showFindInterface)
    }
    @objc func searchTopics(_ sender: Any?) {
        if let item = split.splitViewItems.first, item.isCollapsed { item.animator().isCollapsed = false }
        if let searchItem {
            searchItem.beginSearchInteraction()
            window?.makeFirstResponder(searchItem.searchField)
        }
    }

    func searchFieldDidStartSearching(_ sender: NSSearchField) {
        if let item = split.splitViewItems.first, item.isCollapsed { item.animator().isCollapsed = false }
    }
    @objc func zoomInPage(_ sender: Any?) { web.zoom(by: 1.1) }
    @objc func zoomOutPage(_ sender: Any?) { web.zoom(by: 1 / 1.1) }
    @objc func actualSizePage(_ sender: Any?) { web.zoom(by: nil) }
    @objc func toggleScripts(_ sender: Any?) {
        Preferences.allowScripts.toggle()
        for d in NSDocumentController.shared.documents {
            (d as? ChmDocument)?.bookWindowController?.web.setScriptsEnabled(Preferences.allowScripts)
        }
    }
    @objc func printDocument(_ sender: Any?) {
        guard let window else { return }
        let op = web.webView.printOperation(with: NSPrintInfo.shared)
        op.view?.frame = web.webView.bounds
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    @objc func revealInFinder(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting([book.url]) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): return web.webView.canGoBack
        case #selector(goForward(_:)): return web.webView.canGoForward
        case #selector(goHome(_:)): return book.defaultTopic != nil
        case #selector(toggleScripts(_:)): item.state = Preferences.allowScripts ? .on : .off; return true
        case #selector(findAction(_:)):
            return web.canPerformFind(NSTextFinder.Action(rawValue: item.tag) ?? .showFindInterface)
        default: return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .back: return web.webView.canGoBack
        case .forward: return web.webView.canGoForward
        default: return true
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .back, .forward, .flexibleSpace, .search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func item(_ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: id)
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            i.label = label
            i.toolTip = label
            i.action = action
            i.isBordered = true
            i.autovalidates = true
            i.isNavigational = true
            return i
        }
        switch id {
        case .back: return item("chevron.backward", "Back", #selector(goBack(_:)))
        case .forward: return item("chevron.forward", "Forward", #selector(goForward(_:)))
        case .search:
            let s = NSSearchToolbarItem(itemIdentifier: .search)
            s.searchField.placeholderString = book.index.isEmpty ? "Search Topics" : "Search"
            s.preferredWidthForSearchField = 240
            s.label = "Search"
            sidebar.searchField = s.searchField
            searchItem = s
            return s
        default: return nil
        }
    }
}
