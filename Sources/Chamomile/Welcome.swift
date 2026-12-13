import AppKit
import ChmKit
import SwiftUI
import UniformTypeIdentifiers

// Note: built without Xcode, so SwiftUI macros (@State, @Observable, #Preview)
// are unavailable; all state lives in ObservableObject models.

final class WelcomeModel: ObservableObject {
    struct Recent: Identifiable, Hashable {
        let url: URL
        var title: String?
        var id: URL { url }
    }

    @Published var recents: [Recent] = []
    @Published var selection: URL?
    @Published var showOnLaunch = Preferences.showWelcomeOnLaunch {
        didSet { Preferences.showWelcomeOnLaunch = showOnLaunch }
    }

    func reload() {
        var cache = UserDefaults.standard.dictionary(forKey: "bookTitles") as? [String: String] ?? [:]
        let urls = NSDocumentController.shared.recentDocumentURLs
        recents = urls.map { Recent(url: $0, title: cache[$0.path]) }
        if selection == nil || !urls.contains(where: { $0 == selection }) { selection = urls.first }
        let missing = urls.filter { cache[$0.path] == nil }
        guard !missing.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [String: String] = [:]
            for u in missing { if let t = ChmBook.title(of: u) { found[u.path] = t } }
            DispatchQueue.main.async {
                guard let self else { return }
                cache.merge(found) { $1 }
                UserDefaults.standard.set(cache, forKey: "bookTitles")
                self.recents = self.recents.map { Recent(url: $0.url, title: cache[$0.url.path]) }
            }
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    var open: (URL) -> Void
    var openPanel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Spacer(minLength: 40)
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 128, height: 128)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                Text("Chamomile")
                    .font(.system(size: 34, weight: .bold))
                    .padding(.top, 10)
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                Spacer(minLength: 30)
                VStack(spacing: 8) {
                    Button(action: openPanel) {
                        ActionRowLabel(symbol: "book.pages", title: "Open Help File…", shortcut: "⌘O")
                    }
                    .buttonStyle(ActionRowStyle())
                    .keyboardShortcut("o")
                    if let first = model.recents.first {
                        Button { open(first.url) } label: {
                            ActionRowLabel(symbol: "clock.arrow.circlepath",
                                           title: "Continue Reading",
                                           subtitle: first.title ?? first.url.deletingPathExtension().lastPathComponent,
                                           shortcut: nil)
                        }
                        .buttonStyle(ActionRowStyle())
                    }
                }
                .padding(.horizontal, 48)
                Spacer(minLength: 24)
                Toggle("Show this window when Chamomile opens", isOn: $model.showOnLaunch)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 18)
            }
            .frame(width: 440)

            RecentList(model: model, open: open)
                .frame(width: 330)
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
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

private struct ActionRowLabel: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    let shortcut: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 22)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let shortcut {
                Text(shortcut)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .contentShape(Rectangle())
    }
}

private struct ActionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0.06))
            )
    }
}

private struct RecentList: View {
    @ObservedObject var model: WelcomeModel
    var open: (URL) -> Void

    var body: some View {
        Group {
            if model.recents.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No Recent Help Files")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Files you open will appear here.")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background.opacity(0.5))
            } else {
                List(model.recents, selection: $model.selection) { r in
                    RecentRow(recent: r)
                        .tag(r.url)
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: URL.self) { urls in
                    Button("Open") { urls.forEach(open) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                } primaryAction: { urls in
                    urls.forEach(open)
                }
                .onKeyPress(.return) {
                    if let s = model.selection { open(s); return .handled }
                    return .ignored
                }
                .safeAreaPadding(.top, 36)
            }
        }
    }
}

private struct RecentRow: View {
    let recent: WelcomeModel.Recent

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: recent.url.path))
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(recent.title ?? recent.url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
        .help(recent.url.path)
    }

    private var subtitle: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dir = recent.url.deletingLastPathComponent().path
        if dir.hasPrefix(home) { dir = "~" + dir.dropFirst(home.count) }
        return recent.url.lastPathComponent + " — " + dir
    }
}

final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    let model = WelcomeModel()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 770, height: 460),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = "Welcome to Chamomile"
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isRestorable = false
        super.init(window: window)
        let hosting = NSHostingView(rootView: WelcomeView(
            model: model,
            open: { url in AppDelegate.shared.open(url) },
            openPanel: { NSDocumentController.shared.openDocument(nil) }))
        hosting.sizingOptions = []   // the window owns its size; content fills it edge to edge
        window.contentView = hosting
        window.setContentSize(NSSize(width: 770, height: 460))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present() {
        model.reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
