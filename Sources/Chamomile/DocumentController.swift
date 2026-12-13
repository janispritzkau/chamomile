import AppKit

/// Keeps its own list of recently opened books in addition to the system's.
/// macOS drops the system list whenever the app's code signature changes
/// (every ad-hoc build), which would empty the welcome window after updates.
final class ChmDocumentController: NSDocumentController {
    private let key = "recentBooks"
    private let limit = 20

    private var stored: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue.prefix(limit).map(\.path), forKey: key) }
    }

    override func noteNewRecentDocumentURL(_ url: URL) {
        super.noteNewRecentDocumentURL(url)
        let u = url.standardizedFileURL
        stored = [u] + stored.filter { $0 != u }
    }

    override var recentDocumentURLs: [URL] {
        var seen = Set<String>()
        return (stored + super.recentDocumentURLs.map(\.standardizedFileURL))
            .filter { seen.insert($0.path).inserted && FileManager.default.fileExists(atPath: $0.path) }
    }

    override func clearRecentDocuments(_ sender: Any?) {
        stored = []
        super.clearRecentDocuments(sender)
    }
}
