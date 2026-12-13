import AppKit
import ChmKit

@objc(ChmDocument)
final class ChmDocument: NSDocument {
    private(set) var book: ChmBook!
    private(set) var bookID = ""
    private(set) var session: SearchSession!

    override class var autosavesInPlace: Bool { false }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }

    override func read(from url: URL, ofType typeName: String) throws {
        do {
            book = try BookRegistry.shared.book(at: url)
        } catch {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError, userInfo: [
                NSLocalizedDescriptionKey: "“\(url.lastPathComponent)” couldn’t be opened.",
                NSLocalizedRecoverySuggestionErrorKey: "\(error)",
            ])
        }
        let b = book!
        b.resolveMerges { name in BookRegistry.shared.sibling(named: name, of: b) }
        bookID = BookRegistry.id(for: url)
        session = SearchSession(book: book)
        hasUndoManager = false
    }

    override func data(ofType typeName: String) throws -> Data {
        throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
    }

    override var displayName: String! {
        get { book?.title ?? super.displayName }
        set { super.displayName = newValue }
    }

    override func makeWindowControllers() {
        addWindowController(BookWindowController(document: self))
        AppDelegate.shared.hideWelcome()
        session.start()
    }

    override func close() {
        session?.cancel()
        super.close()
    }

    var bookWindowController: BookWindowController? { windowControllers.first as? BookWindowController }
}
