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

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "ChmViewer").appendingPathComponent("SearchIndex")
    }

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
    var onSelectPath: ((String) -> Void)?

    private let searchField = NSSearchField()
    private let modeControl = NSSegmentedControl(labels: ["Contents", "Index"], trackingMode: .selectOne, target: nil, action: nil)
    private let tocOutline = NSOutlineView()
    private let indexOutline = NSOutlineView()
    private let resultsTable = NSTableView()
    private var tocScroll: NSScrollView!
    private var indexScroll: NSScrollView!
    private var resultsScroll: NSScrollView!
    private let statusLabel = NSTextField(labelWithString: "")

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

    override func loadView() {
        let root = NSView()
        searchField.placeholderString = "Search"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false

        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.selectedSegment = 0
        modeControl.segmentDistribution = .fillEqually
        modeControl.controlSize = .small
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.isHidden = book.index.isEmpty

        tocScroll = makeOutline(tocOutline)
        indexScroll = makeOutline(indexOutline)
        resultsScroll = makeResultsTable()

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        for v in [searchField, modeControl, tocScroll!, indexScroll!, resultsScroll!, statusLabel] as [NSView] { root.addSubview(v) }
        let top = root.safeAreaLayoutGuide.topAnchor
        let listTop = book.index.isEmpty
            ? searchField.bottomAnchor.constraint(equalTo: tocScroll.topAnchor, constant: -6)
            : modeControl.bottomAnchor.constraint(equalTo: tocScroll.topAnchor, constant: -6)
        var cs: [NSLayoutConstraint] = [
            searchField.topAnchor.constraint(equalTo: top, constant: 6),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            modeControl.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            modeControl.leadingAnchor.constraint(equalTo: searchField.leadingAnchor),
            modeControl.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            listTop,
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            statusLabel.topAnchor.constraint(equalTo: tocScroll.topAnchor, constant: 24),
        ]
        for s in [tocScroll!, indexScroll!, resultsScroll!] {
            cs += [s.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                   s.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                   s.bottomAnchor.constraint(equalTo: root.bottomAnchor)]
            if s !== tocScroll { cs.append(s.topAnchor.constraint(equalTo: tocScroll.topAnchor)) }
        }
        NSLayoutConstraint.activate(cs)
        view = root
        session.onProgress = { [weak self] in self?.progressChanged() }
        updateVisibility()
        if book.toc.isEmpty { statusLabel.stringValue = "This file has no table of contents.\nUse Search to find topics." }
    }

    private func makeOutline(_ o: NSOutlineView) -> NSScrollView {
        let col = NSTableColumn(identifier: .init("title"))
        o.addTableColumn(col)
        o.outlineTableColumn = col
        o.headerView = nil
        o.style = .sourceList
        o.rowSizeStyle = .default
        o.floatsGroupRows = false
        o.indentationPerLevel = 13
        o.autoresizesOutlineColumn = true
        o.dataSource = self
        o.delegate = self
        o.target = self
        o.action = #selector(outlineClicked(_:))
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
        resultsTable.addTableColumn(col)
        resultsTable.headerView = nil
        resultsTable.style = .sourceList
        resultsTable.usesAutomaticRowHeights = true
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

    // MARK: Modes & search

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        mode = Mode(rawValue: sender.selectedSegment) ?? .contents
        searchField.placeholderString = mode == .index ? "Filter Index" : "Search"
        applyQuery(force: true)
    }

    func focusSearch() {
        if mode == .index { modeControl.selectedSegment = 0; mode = .contents; searchField.placeholderString = "Search" }
        view.window?.makeFirstResponder(searchField)
        applyQuery(force: true)
    }

    @objc private func searchChanged(_ sender: Any?) { scheduleQuery() }
    func debugSetQuery(_ q: String) { searchField.stringValue = q; scheduleQuery() }
    func controlTextDidChange(_ obj: Notification) { scheduleQuery() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let table: NSTableView = query.isEmpty || mode == .index ? (mode == .index ? indexOutline : tocOutline) : resultsTable
        if sel == #selector(NSResponder.moveDown(_:)) {
            view.window?.makeFirstResponder(table)
            if table.selectedRow < 0, table.numberOfRows > 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
            return true
        }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            if table === resultsTable, !results.isEmpty {
                let row = max(0, resultsTable.selectedRow)
                resultsTable.selectRowIndexes([row], byExtendingSelection: false)
                onSelectPath?(results[row].path)
            }
            return true
        }
        return false
    }

    private var query: String { searchField.stringValue.trimmingCharacters(in: .whitespaces) }

    private func scheduleQuery() {
        searchWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.applyQuery(force: false) }
        searchWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (mode == .index ? 0.05 : 0.18), execute: w)
    }

    private func applyQuery(force: Bool) {
        let q = query
        if !force && q == lastQuery { return }
        lastQuery = q
        if mode == .index {
            if q.isEmpty { indexItems = book.index }
            else {
                let lq = q.lowercased()
                indexItems = book.index.filter { n in
                    n.title.lowercased().contains(lq) || n.children.contains { $0.title.lowercased().contains(lq) }
                }
            }
            indexOutline.reloadData()
            if !q.isEmpty { indexOutline.expandItem(nil, expandChildren: true) }
            updateVisibility()
            return
        }
        guard !q.isEmpty else { results = []; resultsTable.reloadData(); updateVisibility(); return }
        updateVisibility()
        session.search(q) { [weak self] hits in
            guard let self, self.query == q else { return }
            self.results = hits
            self.resultsTable.reloadData()
            self.updateVisibility()
        }
    }

    private func progressChanged() {
        updateVisibility()
        if session.isReady, !query.isEmpty, mode == .contents { applyQuery(force: true) }
    }

    private func updateVisibility() {
        let searching = mode == .contents && !query.isEmpty
        tocScroll.isHidden = !(mode == .contents && !searching)
        indexScroll.isHidden = mode != .index
        resultsScroll.isHidden = !searching
        var status = ""
        if searching {
            if let p = session.progress, !session.isReady {
                status = "Indexing topics… \(Int(Double(p.done) / Double(max(p.total, 1)) * 100))%"
            } else if results.isEmpty, session.isReady {
                status = "No results"
            }
        } else if mode == .index, indexItems.isEmpty {
            status = "No matching keywords"
        } else if mode == .contents, book.toc.isEmpty {
            status = "This file has no table of contents.\nUse Search to find topics."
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
        let isFolder = !node.children.isEmpty && o === tocOutline
        cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize, weight: isFolder && node.parent == nil ? .medium : .regular)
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
        if let l = node.local {
            onSelectPath?(l)
        } else if !node.children.isEmpty && !fromKeyboard {
            if o.isItemExpanded(node) { o.collapseItem(node) } else { o.expandItem(node) }
        }
    }

    @objc private func menuOpen(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { onSelectPath?(p) }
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
        onSelectPath?(results[resultsTable.selectedRow].path)
    }

    @objc private func resultClicked(_ t: NSTableView) {
        guard t.clickedRow >= 0 else { return }
        onSelectPath?(results[t.clickedRow].path)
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
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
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
