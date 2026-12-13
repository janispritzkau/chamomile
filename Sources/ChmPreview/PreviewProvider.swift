import ChmKit
import Foundation
import QuickLookUI
import UniformTypeIdentifiers

@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let book = try ChmBook(url: request.fileURL)
        let result = try PreviewBuilder(book: book).build()
        let title = book.title
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 900, height: 820)) { reply in
            reply.stringEncoding = .utf8
            reply.title = title
            reply.attachments = result.attachments.mapValues {
                QLPreviewReplyAttachment(data: $0.data, contentType: UTType(mimeType: $0.mime) ?? .data)
            }
            return Data(result.html.utf8)
        }
    }
}
