import AppKit
import ChmKit
import WebKit

final class WebViewController: NSViewController, WKNavigationDelegate, WKUIDelegate {
    let book: ChmBook
    let bookID: String
    private(set) var webView: WKWebView!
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

        webView = ChmWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.underPageBackgroundColor = .white
        webView.pageZoom = Preferences.zoom

        let container = ContentContainerView(webView: webView)
        textFinder.client = webView
        textFinder.findBarContainer = container
        textFinder.isIncrementalSearchingEnabled = true
        textFinder.incrementalSearchingShouldDimContentView = false
        view = container

        observations.append(webView.observe(\.url, options: [.new]) { [weak self] _, _ in self?.urlChanged() })
        observations.append(webView.observe(\.title, options: [.new]) { [weak self] _, _ in self?.urlChanged() })
    }

    private let textFinder = NSTextFinder()
    /// Text to select once the next page finishes loading (from a search result).
    var pendingHighlight: String?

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

    func performFind(_ action: NSTextFinder.Action) {
        textFinder.performAction(action)
    }

    func canPerformFind(_ action: NSTextFinder.Action) -> Bool {
        textFinder.validateAction(action)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        textFinder.noteClientStringWillChange()
        guard let term = pendingHighlight else { return }
        pendingHighlight = nil
        let cfg = WKFindConfiguration()
        cfg.wraps = true
        cfg.caseSensitive = false
        webView.find(term, configuration: cfg) { _ in }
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
    static var showWelcomeOnLaunch: Bool {
        get { UserDefaults.standard.object(forKey: "showWelcomeOnLaunch") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showWelcomeOnLaunch") }
    }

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

/// Read-only for the find bar (hides "Replace").
final class ChmWebView: WKWebView {
    @objc override var isEditable: Bool { false }
}

/// Hosts the web view so it extends under the toolbar (macOS 26+), and the
/// standard find bar provided by NSTextFinder.
final class ContentContainerView: NSView, NSTextFinderBarContainer {
    let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        addSubview(webView)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var barConstraints: [NSLayoutConstraint] = []
    private var hiddenObservation: NSKeyValueObservation?

    var findBarView: NSView? {
        willSet {
            NSLayoutConstraint.deactivate(barConstraints)
            barConstraints = []
            findBarView?.removeFromSuperview()
        }
        didSet {
            if let bar = findBarView {
                // The bar sizes itself with Auto Layout; pin it full width just
                // below the toolbar, like Safari's.
                bar.translatesAutoresizingMaskIntoConstraints = false
                addSubview(bar, positioned: .above, relativeTo: webView)
                barConstraints = [
                    bar.leadingAnchor.constraint(equalTo: leadingAnchor),
                    bar.trailingAnchor.constraint(equalTo: trailingAnchor),
                    bar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
                ]
                NSLayoutConstraint.activate(barConstraints)
                // Recent NSTextFinder versions show and hide the bar view
                // directly instead of going through isFindBarVisible.
                hiddenObservation = bar.observe(\.isHidden) { [weak self] _, _ in self?.needsLayout = true }
            }
            needsLayout = true
        }
    }

    var isFindBarVisible = false {
        didSet {
            findBarView?.isHidden = !isFindBarVisible
            needsLayout = true
        }
    }

    func findBarViewDidChangeHeight() { needsLayout = true }
    func contentView() -> NSView? { webView }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        let top = safeAreaInsets.top
        var barHeight: CGFloat = 0
        if let bar = findBarView, !bar.isHidden {
            barHeight = bar.frame.height > 0 ? bar.frame.height : bar.fittingSize.height
        }
        if #available(macOS 26.0, *) {
            if webView.frame != bounds { webView.frame = bounds }
            if webView.obscuredContentInsets.top != top + barHeight {
                webView.obscuredContentInsets = NSEdgeInsets(top: top + barHeight, left: 0, bottom: 0, right: 0)
            }
        } else {
            let frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - top - barHeight))
            if webView.frame != frame { webView.frame = frame }
        }
    }
}
