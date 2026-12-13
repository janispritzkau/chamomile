import AppKit
import ChmKit

/// Owns the search indexes for a book (and the files merged into its contents)
/// and runs builds/queries off the main thread.
final class SearchSession {
    let book: ChmBook
    private let queue = DispatchQueue(label: "chm.search", qos: .utility)
    /// (index, path prefix for hits) — prefix is "" for the main book, "other.chm::" for merged ones.
    private var indexes: [(SearchIndex, String)] = []
    private(set) var progress: (done: Int, total: Int)?
    private(set) var isReady = false
    private var cancelled = false
    var onProgress: (() -> Void)?

    init(book: ChmBook) { self.book = book }

    static let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Chamomile").appendingPathComponent("SearchIndex")
        // Drop indexes written by older versions of the index format.
        if UserDefaults.standard.integer(forKey: "searchIndexVersion") != SearchIndex.formatVersion {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.set(SearchIndex.formatVersion, forKey: "searchIndexVersion")
        }
        return dir
    }()

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            let books = [(self.book, "")] + self.book.mergedBooks.map { ($0, $0.url.lastPathComponent + "::") }
            var opened: [(SearchIndex, ChmBook, String)] = []
            for (b, prefix) in books {
                if let idx = try? SearchIndex.open(for: b, directory: Self.cacheDirectory) { opened.append((idx, b, prefix)) }
            }
            let pending = opened.filter { !$0.0.isComplete }
            let total = pending.reduce(0) { $0 + $1.1.topics.count }
            var base = 0
            for (idx, b, _) in pending {
                if self.cancelled { return }
                do {
                    try idx.build(b, isCancelled: { [weak self] in self?.cancelled ?? true }) { done, _ in
                        let d = base + done
                        DispatchQueue.main.async { self.progress = (d, total); self.onProgress?() }
                    }
                } catch { NSLog("indexing \(b.url.lastPathComponent) failed: \(error)") }
                base += b.topics.count
            }
            self.indexes = opened.map { ($0.0, $0.2) }
            DispatchQueue.main.async { self.isReady = true; self.progress = nil; self.onProgress?() }
        }
    }

    func cancel() { cancelled = true }

    func search(_ q: String, completion: @escaping ([SearchIndex.Hit]) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            var all: [SearchIndex.Hit] = []
            for (idx, prefix) in self.indexes {
                let hits = (try? idx.search(q)) ?? []
                all += prefix.isEmpty ? hits : hits.map { $0.withPath(prefix + $0.path) }
            }
            all.sort { $0.rank < $1.rank }
            let top = Array(all.prefix(300))
            DispatchQueue.main.async { completion(top) }
        }
    }
}

final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate,
    NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {

    enum Mode: Int { case contents = 0, index = 1 }

    let book: ChmBook
    let session: SearchSession
    /// Opens a topic; the second argument is the search query that led there, if any.
    var onSelectPath: ((String, String?) -> Void)?

    /// The toolbar's search field; the sidebar shows its results.
    weak var searchField: NSSearchField? {
        didSet {
            searchField?.delegate = self
            searchField?.target = self
            searchField?.action = #selector(searchChanged(_:))
        }
    }

    private let modeControl = NSSegmentedControl(labels: ["Contents", "Index"], trackingMode: .selectOne, target: nil, action: nil)
    private let tocOutline = NSOutlineView()
    private let indexOutline = NSOutlineView()
    private let resultsTable = NSTableView()
    private var tocScroll: NSScrollView!
    private var indexScroll: NSScrollView!
    private var resultsScroll: NSScrollView!
    private let header = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()

    private var mode: Mode = .contents
    private var results: [SearchIndex.Hit] = []
    private var indexItems: [TocNode] = []
    private var pathToNode: [String: TocNode] = [:]
    private var suppressSelection = false
    private var searchWork: DispatchWorkItem?
    private var lastQuery = ""

    init(book: ChmBook, session: SearchSession) {
        self.book = book
        self.session = session
        super.init(nibName: nil, bundle: nil)
        func walk(_ nodes: [TocNode]) {
            for n in nodes {
                if let l = n.local {
                    let k = ChmBook.stripFragment(l).lowercased()
                    if pathToNode[k] == nil { pathToNode[k] = n }
                }
                walk(n.children)
            }
        }
        walk(book.toc)
        indexItems = book.index
    }

    required init?(coder: NSCoder) { fatalError() }

    var initialFirstResponder: NSView { tocOutline }

    override func loadView() {
        let root = NSView()
        let hasIndex = !book.index.isEmpty

        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.selectedSegment = 0
        modeControl.segmentDistribution = .fillEqually
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.isHidden = !hasIndex

        tocScroll = makeOutline(tocOutline)
        indexScroll = makeOutline(indexOutline)
        resultsScroll = makeResultsTable()

        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        for v in [tocScroll!, indexScroll!, resultsScroll!, modeControl, header, spinner, statusLabel] as [NSView] { root.addSubview(v) }
        let safeTop = root.safeAreaLayoutGuide.topAnchor
        var cs: [NSLayoutConstraint] = [
            modeControl.topAnchor.constraint(equalTo: safeTop, constant: 4),
            modeControl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            modeControl.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            header.topAnchor.constraint(equalTo: hasIndex ? modeControl.bottomAnchor : safeTop, constant: hasIndex ? 10 : 4),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -6),
            spinner.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            statusLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -40),
        ]
        for s in [tocScroll!, indexScroll!] {
            cs += [s.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                   s.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                   s.bottomAnchor.constraint(equalTo: root.bottomAnchor)]
            if hasIndex {
                s.automaticallyAdjustsContentInsets = false
                cs.append(s.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 6))
            } else {
                // Let the list scroll under the toolbar.
                cs.append(s.topAnchor.constraint(equalTo: root.topAnchor))
            }
        }
        resultsScroll.automaticallyAdjustsContentInsets = false
        cs += [resultsScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
               resultsScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
               resultsScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
               resultsScroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4)]
        NSLayoutConstraint.activate(cs)
        view = root
        session.onProgress = { [weak self] in self?.progressChanged() }
        updateVisibility()
    }

    private func makeOutline(_ o: NSOutlineView) -> NSScrollView {
        let col = NSTableColumn(identifier: .init("title"))
        o.addTableColumn(col)
        o.outlineTableColumn = col
        o.headerView = nil
        o.style = .sourceList
        o.rowSizeStyle = .default
        o.floatsGroupRows = false
        o.autoresizesOutlineColumn = true
        o.dataSource = self
        o.delegate = self
        o.target = self
        o.action = #selector(outlineClicked(_:))
        o.menu = contextMenu()
        let s = NSScrollView()
        s.documentView = o
        s.hasVerticalScroller = true
        s.drawsBackground = false
        s.autohidesScrollers = true
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func makeResultsTable() -> NSScrollView {
        let col = NSTableColumn(identifier: .init("hit"))
        col.resizingMask = .autoresizingMask
        resultsTable.addTableColumn(col)
        resultsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        resultsTable.headerView = nil
        resultsTable.style = .sourceList
        resultsTable.rowHeight = 58   // title + two snippet lines, like Mail's message list
        resultsTable.dataSource = self
        resultsTable.delegate = self
        resultsTable.target = self
        resultsTable.action = #selector(resultClicked(_:))
        let s = NSScrollView()
        s.documentView = resultsTable
        s.hasVerticalScroller = true
        s.drawsBackground = false
        s.autohidesScrollers = true
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "Expand All", action: #selector(expandAll(_:)), keyEquivalent: "").target = self
        m.addItem(withTitle: "Collapse All", action: #selector(collapseAll(_:)), keyEquivalent: "").target = self
        return m
    }

    @objc private func expandAll(_ sender: Any?) {
        let o = mode == .index ? indexOutline : tocOutline
        if o.clickedRow >= 0, let n = o.item(atRow: o.clickedRow) { o.expandItem(n, expandChildren: true) }
        else { o.expandItem(nil, expandChildren: true) }
    }

    @objc private func collapseAll(_ sender: Any?) {
        let o = mode == .index ? indexOutline : tocOutline
        o.collapseItem(nil, collapseChildren: true)
    }

    // MARK: Modes & search

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        mode = Mode(rawValue: sender.selectedSegment) ?? .contents
        applyQuery(force: true)
        view.window?.makeFirstResponder(mode == .index ? indexOutline : tocOutline)
    }

    @objc func searchChanged(_ sender: Any?) { scheduleQuery() }
    func debugSetQuery(_ q: String) { searchField?.stringValue = q; scheduleQuery() }
    func debugShowIndex() { guard !modeControl.isHidden else { return }; modeControl.selectedSegment = 1; modeChanged(modeControl) }
    func controlTextDidChange(_ obj: Notification) { scheduleQuery() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let table: NSTableView = isSearching ? resultsTable : (mode == .index ? indexOutline : tocOutline)
        if sel == #selector(NSResponder.moveDown(_:)) {
            view.window?.makeFirstResponder(table)
            if table.selectedRow < 0, table.numberOfRows > 0 {
                table.selectRowIndexes([0], byExtendingSelection: false)
                table.scrollRowToVisible(0)
            }
            return true
        }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            if table === resultsTable, !results.isEmpty {
                let row = max(0, resultsTable.selectedRow)
                resultsTable.selectRowIndexes([row], byExtendingSelection: false)
                openResult(row)
            } else if mode == .index, let first = indexItems.first {
                open(first, in: indexOutline, fromKeyboard: false)
            }
            return true
        }
        return false
    }

    private var query: String { (searchField?.stringValue ?? "").trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { mode == .contents && !query.isEmpty }

    private func scheduleQuery() {
        searchWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.applyQuery(force: false) }
        searchWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (mode == .index ? 0.05 : 0.15), execute: w)
    }

    private func applyQuery(force: Bool) {
        let q = query
        if !force && q == lastQuery { return }
        lastQuery = q
        if mode == .index {
            if q.isEmpty { indexItems = book.index }
            else {
                let lq = q.lowercased()
                // Keywords that start with the query first, then ones that merely contain it.
                let matching = book.index.filter { n in
                    n.title.lowercased().contains(lq) || n.children.contains { $0.title.lowercased().contains(lq) }
                }
                indexItems = matching.filter { $0.title.lowercased().hasPrefix(lq) } + matching.filter { !$0.title.lowercased().hasPrefix(lq) }
            }
            indexOutline.reloadData()
            if !q.isEmpty && indexItems.count < 60 { indexOutline.expandItem(nil, expandChildren: true) }
            if !indexItems.isEmpty { indexOutline.scrollRowToVisible(0) }
            updateVisibility()
            return
        }
        guard !q.isEmpty else { results = []; resultsTable.reloadData(); updateVisibility(); return }
        updateVisibility()
        session.search(q) { [weak self] hits in
            guard let self, self.query == q else { return }
            self.results = hits
            self.resultsTable.reloadData()
            if !hits.isEmpty { self.resultsTable.scrollRowToVisible(0) }
            self.updateVisibility()
        }
    }

    private func progressChanged() {
        updateVisibility()
        if session.isReady, isSearching { applyQuery(force: true) }
    }

    private func updateVisibility() {
        let searching = isSearching
        tocScroll.isHidden = !(mode == .contents && !searching)
        indexScroll.isHidden = mode != .index
        resultsScroll.isHidden = !searching
        header.isHidden = !searching
        var status = ""
        if searching {
            if let p = session.progress, !session.isReady {
                header.stringValue = "Indexing… \(Int(Double(p.done) / Double(max(p.total, 1)) * 100))%"
                spinner.startAnimation(nil)
            } else {
                spinner.stopAnimation(nil)
                header.stringValue = results.isEmpty ? "" : (results.count == 1 ? "1 Topic" : "\(results.count) Topics")
                if results.isEmpty, session.isReady { status = "No Results" }
            }
        } else {
            spinner.stopAnimation(nil)
            if mode == .index, indexItems.isEmpty { status = "No Matching Keywords" }
            else if mode == .contents, book.toc.isEmpty { status = "No Table of Contents\nUse Search to find topics." }
        }
        statusLabel.stringValue = status
        statusLabel.isHidden = status.isEmpty
    }

    // MARK: Reveal current topic

    func reveal(path: String) {
        guard let node = pathToNode[ChmBook.stripFragment(path).lowercased()] else {
            suppressSelection = true
            tocOutline.deselectAll(nil)
            suppressSelection = false
            return
        }
        var chain: [TocNode] = []
        var p = node.parent
        while let x = p { chain.insert(x, at: 0); p = x.parent }
        for c in chain { tocOutline.expandItem(c) }
        let row = tocOutline.row(forItem: node)
        guard row >= 0 else { return }
        suppressSelection = true
        tocOutline.selectRowIndexes([row], byExtendingSelection: false)
        suppressSelection = false
        tocOutline.scrollRowToVisible(row)
    }

    // MARK: Outline data source

    private func roots(_ o: NSOutlineView) -> [TocNode] { o === tocOutline ? book.toc : indexItems }

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? TocNode)?.children.count ?? roots(o).count
    }

    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? TocNode)?.children[index] ?? roots(o)[index]
    }

    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? TocNode)?.children.isEmpty ?? true)
    }

    func outlineView(_ o: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TocNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = (o.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let c = NSTableCellView()
            c.identifier = id
            let t = NSTextField(labelWithString: "")
            t.lineBreakMode = .byTruncatingTail
            t.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(t)
            c.textField = t
            NSLayoutConstraint.activate([
                t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                t.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = node.title
        cell.toolTip = node.title
        cell.textField?.textColor = node.local == nil && node.children.isEmpty ? .secondaryLabelColor : .labelColor
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection, let o = notification.object as? NSOutlineView,
              NSApp.currentEvent?.type == .keyDown else { return }
        // Keyboard navigation opens topics as you move; clicks are handled in outlineClicked.
        open(o.item(atRow: o.selectedRow) as? TocNode, in: o, fromKeyboard: true)
    }

    @objc private func outlineClicked(_ o: NSOutlineView) {
        guard o.clickedRow >= 0, let node = o.item(atRow: o.clickedRow) as? TocNode else { return }
        open(node, in: o, fromKeyboard: false)
    }

    private func open(_ node: TocNode?, in o: NSOutlineView, fromKeyboard: Bool) {
        guard let node else { return }
        if o === indexOutline, node.targets.count > 1 {
            if fromKeyboard { return }
            let menu = NSMenu()
            for t in node.targets {
                let mi = NSMenuItem(title: t.title, action: #selector(menuOpen(_:)), keyEquivalent: "")
                mi.representedObject = t.local
                mi.target = self
                menu.addItem(mi)
            }
            let rect = o.rect(ofRow: o.row(forItem: node))
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX + 20, y: rect.maxY), in: o)
            return
        }
        if let l = node.local { onSelectPath?(l, nil) }
        // Clicking a chapter also opens it up, like a disclosure.
        if !fromKeyboard, !node.children.isEmpty, !o.isItemExpanded(node) {
            o.animator().expandItem(node)
        } else if !fromKeyboard, node.local == nil, o.isItemExpanded(node) {
            o.animator().collapseItem(node)
        }
    }

    @objc private func menuOpen(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { onSelectPath?(p, nil) }
    }

    // MARK: Results table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let hit = results[row]
        let id = NSUserInterfaceItemIdentifier("hit")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ResultCell) ?? ResultCell(identifier: id)
        cell.configure(hit)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard NSApp.currentEvent?.type == .keyDown, resultsTable.selectedRow >= 0 else { return }
        openResult(resultsTable.selectedRow)
    }

    @objc private func resultClicked(_ t: NSTableView) {
        guard t.clickedRow >= 0 else { return }
        openResult(t.clickedRow)
    }

    private func openResult(_ row: Int) {
        guard row < results.count else { return }
        // Highlight the longest search term on the page.
        let term = query.split(separator: " ").map(String.init).max { $0.count < $1.count }
        onSelectPath?(results[row].path, term)
    }
}

final class ResultCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let snippet = NSTextField(wrappingLabelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        snippet.font = .systemFont(ofSize: 11)
        snippet.textColor = .secondaryLabelColor
        snippet.maximumNumberOfLines = 2
        snippet.lineBreakMode = .byTruncatingTail
        snippet.cell?.truncatesLastVisibleLine = true
        // Let the column width win over the labels' natural width so long
        // titles truncate instead of being clipped by the sidebar edge.
        for label in [title, snippet] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        let stack = NSStackView(views: [title, snippet])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
            snippet.widthAnchor.constraint(equalTo: stack.widthAnchor),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ hit: SearchIndex.Hit) {
        title.stringValue = hit.title
        let s = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        let strong: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor]
        var bold = false
        var chunk = ""
        func flush() { if !chunk.isEmpty { s.append(NSAttributedString(string: chunk, attributes: bold ? strong : base)); chunk = "" } }
        for ch in hit.snippet {
            if ch == "\u{2}" { flush(); bold = true }
            else if ch == "\u{3}" { flush(); bold = false }
            else { chunk.append(ch) }
        }
        flush()
        snippet.attributedStringValue = s
        toolTip = hit.title
    }
}
