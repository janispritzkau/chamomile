import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class WelcomeModel: ObservableObject {
    @Published var recents: [URL] = []
    @Published var selection: URL?

    func reload() {
        recents = NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    var open: (URL) -> Void
    var openPanel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Spacer()
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                Text("CHM Viewer")
                    .font(.system(size: 26, weight: .semibold))
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: openPanel) {
                    Label("Open Help File…", systemImage: "folder")
                        .frame(maxWidth: 220)
                }
                .controlSize(.large)
                .keyboardShortcut("o")
                Text("or drop a .chm file here")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)

            Divider()

            Group {
                if model.recents.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "clock")
                            .font(.system(size: 22))
                            .foregroundStyle(.tertiary)
                        Text("No Recent Files")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(model.recents, id: \.self, selection: $model.selection) { url in
                        RecentRow(url: url)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { open(url) }
                            .onTapGesture { model.selection = url }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .onKeyPress(.return) {
                        if let s = model.selection { open(s); return .handled }
                        return .ignored
                    }
                    .contextMenu(forSelectionType: URL.self) { urls in
                        Button("Open") { urls.forEach(open) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                    } primaryAction: { urls in urls.forEach(open) }
                }
            }
            .frame(width: 330)
            .background(.background.opacity(0.4))
        }
        .frame(width: 720, height: 420)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url, url.pathExtension.lowercased() == "chm" { DispatchQueue.main.async { open(url) } }
                }
            }
            return true
        }
    }
}

private struct RecentRow: View {
    let url: URL

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(abbreviated(url.deletingLastPathComponent().path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
        .help(url.path)
    }

    private func abbreviated(_ p: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }
}

final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    let model = WelcomeModel()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = "Welcome to CHM Viewer"
        let bg = NSVisualEffectView()
        bg.material = .underWindowBackground
        bg.blendingMode = .behindWindow
        bg.state = .active
        window.contentView = bg
        super.init(window: window)
        let host = NSHostingView(rootView: WelcomeView(
            model: model,
            open: { url in AppDelegate.shared.open(url) },
            openPanel: { NSDocumentController.shared.openDocument(nil) }))
        host.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            host.topAnchor.constraint(equalTo: bg.topAnchor),
            host.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
        ])
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present() {
        model.reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
