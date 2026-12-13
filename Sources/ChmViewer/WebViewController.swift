import AppKit
import ChmKit
import WebKit

final class WebViewController: NSViewController, WKNavigationDelegate, WKUIDelegate, NSSearchFieldDelegate {
    let book: ChmBook
    let bookID: String
    private(set) var webView: WKWebView!
    private let findBar = NSStackView()
    private let findField = NSSearchField()
    private var observations: [NSKeyValueObservation] = []

    /// Called with (archive path, page title) whenever the main frame shows a new topic.
    var onNavigate: ((String, String?) -> Void)?
    /// Called for links into other CHM files that can't be found.
    var onMissingFile: ((CrossLink) -> Void)?

    static let schemeHandler = ChmSchemeHandler()

    init(book: ChmBook, bookID: String) {
        self.book = book
        self.bookID = bookID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(Self.schemeHandler, forURLScheme: "chm")
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = Preferences.allowScripts
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let ucc = config.userContentController
        ucc.addUserScript(WKUserScript(source: WebSetup.shim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        WebSetup.withRules { [weak ucc] rules in ucc?.add(rules) }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.underPageBackgroundColor = .white
        webView.pageZoom = Preferences.zoom
        webView.translatesAutoresizingMaskIntoConstraints = false

        // Find bar
        findField.placeholderString = "Find in Page"
        findField.delegate = self
        findField.sendsWholeSearchString = false
        findField.target = self
        findField.action = #selector(findNext(_:))
        let prev = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous")!, target: self, action: #selector(findPrevious(_:)))
        let next = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next")!, target: self, action: #selector(findNext(_:)))
        let done = NSButton(title: "Done", target: self, action: #selector(hideFindBar(_:)))
        for b in [prev, next] { b.bezelStyle = .accessoryBarAction; b.isBordered = true }
        done.bezelStyle = .accessoryBarAction
        done.controlSize = .small
        findField.controlSize = .small
        findBar.orientation = .horizontal
        findBar.spacing = 6
        findBar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        findBar.addArrangedSubview(findField)
        findBar.addArrangedSubview(prev)
        findBar.addArrangedSubview(next)
        findBar.addArrangedSubview(done)
        findBar.isHidden = true
        findBar.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        let barContainer = NSStackView(views: [findBar, line])
        barContainer.orientation = .vertical
        barContainer.spacing = 0
        barContainer.translatesAutoresizingMaskIntoConstraints = false
        line.isHidden = true
        self.findSeparator = line

        let root = NSView()
        root.addSubview(webView)
        root.addSubview(barContainer)
        NSLayoutConstraint.activate([
            barContainer.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            barContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            barContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            webView.topAnchor.constraint(equalTo: barContainer.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root

        observations.append(webView.observe(\.url, options: [.new]) { [weak self] _, _ in self?.urlChanged() })
        observations.append(webView.observe(\.title, options: [.new]) { [weak self] _, _ in self?.urlChanged() })
    }

    private var findSeparator: NSBox?

    // MARK: Loading

    /// Loads a topic. `path` is an archive path ("/a.htm#x") or a cross-file
    /// reference ("other.chm::/a.htm"), resolved relative to `relativeTo` (default: this book).
    func load(path: String, relativeTo base: ChmBook? = nil) {
        var targetID = bookID
        var targetPath = path
        if let link = CrossLink(path) {
            guard let other = BookRegistry.shared.sibling(named: link.fileName, of: base ?? book) else {
                onMissingFile?(link)
                return
            }
            targetID = BookRegistry.id(for: other.url)
            targetPath = link.path
            if let i = path.firstIndex(of: "#"), !targetPath.contains("#") { targetPath += String(path[i...]) }
        } else if path.contains("://") {
            if let u = URL(string: path) { NSWorkspace.shared.open(u) }
            return
        } else if let base, base !== book {
            targetID = BookRegistry.id(for: base.url)
        }
        guard let url = ChmURL.make(bookID: targetID, path: targetPath) else { return }
        if let cur = webView.url, cur.path.lowercased() == url.path.lowercased(), cur.host == url.host, let frag = url.fragment {
            webView.evaluateJavaScript("location.hash = \(jsString(frag))")
            return
        }
        webView.load(URLRequest(url: url))
    }

    /// The current topic as a TOC key: "/a.htm" for this book, "other.chm::/a.htm" for siblings.
    var currentPath: String? {
        guard let u = webView.url, u.scheme == "chm", let host = u.host?.lowercased() else { return nil }
        if host == bookID.lowercased() { return u.path }
        guard let other = BookRegistry.shared.book(id: host) else { return nil }
        return other.url.lastPathComponent + "::" + u.path
    }

    private func urlChanged() {
        guard let p = currentPath else { return }
        onNavigate?(p, webView.title)
    }

    func setScriptsEnabled(_ on: Bool) {
        webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = on
        webView.reload()
    }

    // MARK: Zoom

    func zoom(by factor: CGFloat?) {
        let z = factor.map { min(3, max(0.5, webView.pageZoom * $0)) } ?? 1
        webView.pageZoom = z
        Preferences.zoom = z
    }

    // MARK: Find

    @objc func showFindBar(_ sender: Any?) {
        findBar.isHidden = false
        findSeparator?.isHidden = false
        view.window?.makeFirstResponder(findField)
    }

    @objc func hideFindBar(_ sender: Any?) {
        findBar.isHidden = true
        findSeparator?.isHidden = true
        view.window?.makeFirstResponder(webView)
    }

    @objc func findNext(_ sender: Any?) { find(backwards: false) }
    @objc func findPrevious(_ sender: Any?) { find(backwards: true) }

    private func find(backwards: Bool) {
        if findBar.isHidden { showFindBar(nil) }
        let s = findField.stringValue
        guard !s.isEmpty else { return }
        let cfg = WKFindConfiguration()
        cfg.backwards = backwards
        cfg.wraps = true
        cfg.caseSensitive = false
        webView.find(s, configuration: cfg) { [weak self] result in
            self?.findField.textColor = result.matchFound ? .labelColor : .systemRed
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { hideFindBar(nil); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            find(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            return true
        }
        return false
    }

    // MARK: Navigation policy

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        let scheme = url.scheme?.lowercased() ?? ""
        let isMain = action.targetFrame?.isMainFrame ?? true
        switch scheme {
        case "chm":
            if CrossLink(url.path) != nil, isMain {
                // "chm://<id>/other.chm::/x.htm": resolve against the book that page came from.
                decisionHandler(.cancel)
                let from = url.host.flatMap { BookRegistry.shared.book(id: $0) }
                load(path: url.path + (url.fragment.map { "#\($0)" } ?? ""), relativeTo: from)
                return
            }
            decisionHandler(.allow)
        case "ms-its", "mk", "its":
            decisionHandler(.cancel)
            if CrossLink(url.absoluteString) != nil {
                let from = webView.url?.host.flatMap { BookRegistry.shared.book(id: $0) }
                load(path: url.absoluteString, relativeTo: from)
            }
        case "about", "data", "blob", "javascript":
            decisionHandler(.allow)
        case "http", "https", "mailto", "ftp":
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated || action.targetFrame == nil {
                NSWorkspace.shared.open(url)
            }
        default:
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // target=_blank and window.open: stay in this window.
        if let url = action.request.url {
            if url.scheme == "chm" { webView.load(URLRequest(url: url)) }
            else if ["http", "https", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler() // help pages rarely need alerts; never block on them
    }

    private func jsString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }
}

enum Preferences {
    static var allowScripts: Bool {
        get { UserDefaults.standard.object(forKey: "allowScripts") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "allowScripts") }
    }

    static var zoom: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "pageZoom") as? Double ?? 1) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "pageZoom") }
    }

    static func lastTopic(for url: URL) -> String? {
        (UserDefaults.standard.dictionary(forKey: "lastTopics") as? [String: String])?[url.standardizedFileURL.path]
    }

    static func setLastTopic(_ path: String, for url: URL) {
        var d = (UserDefaults.standard.dictionary(forKey: "lastTopics") as? [String: String]) ?? [:]
        d[url.standardizedFileURL.path] = path
        if d.count > 300 { d = Dictionary(uniqueKeysWithValues: d.suffix(200).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(d, forKey: "lastTopics")
    }
}
