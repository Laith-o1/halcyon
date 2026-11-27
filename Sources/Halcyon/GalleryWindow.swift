import AppKit
import HalcyonCore
import SwiftUI
import UniformTypeIdentifiers

/// Gallery: a grid of every installed wallpaper with engine-rendered previews.
/// Click to apply; drop a `.halcyon` folder anywhere on the window to import it.
@MainActor
final class GalleryModel: ObservableObject {
    @Published var packs: [WallpaperPack] = []
    @Published var thumbnails: [String: NSImage] = [:]
    @Published var selectedID: String?
    @Published var message: String?

    let registry: WallpaperRegistry
    var onSelect: (WallpaperPack) -> Void = { _ in }
    private var rendering = false

    init(registry: WallpaperRegistry) { self.registry = registry }

    func refresh(selected: String?) {
        packs = registry.packs
        selectedID = selected
        renderMissingThumbnails()
    }

    private static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halcyon/Thumbnails", isDirectory: true)
    }

    private func cacheURL(_ p: WallpaperPack) -> URL {
        Self.cacheFolder.appendingPathComponent("\(p.id)-\(p.manifest.version).png")
    }

    /// Render previews one per run-loop turn (timers, not Tasks: web previews spin a nested run loop
    /// that must be able to drain the main queue). Cheap packs first, web pages last.
    private func renderMissingThumbnails() {
        guard !rendering else { return }
        rendering = true
        try? FileManager.default.createDirectory(at: Self.cacheFolder, withIntermediateDirectories: true)
        let queue = packs.filter { thumbnails[$0.id] == nil }.sorted { ($0.manifest.type == .web ? 1 : 0) < ($1.manifest.type == .web ? 1 : 0) }
        renderNext(queue[...])
    }

    private func renderNext(_ queue: ArraySlice<WallpaperPack>) {
        guard let pack = queue.first else { rendering = false; return }
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderThumbnail(pack)
                self.renderNext(queue.dropFirst())
            }
        }
    }

    private func renderThumbnail(_ pack: WallpaperPack) {
        let url = cacheURL(pack)
        if let img = NSImage(contentsOf: url), isCacheFresh(url, for: pack) { thumbnails[pack.id] = img; return }
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        do {
            let runtime = try RuntimeFactory.shared.makeRuntime(for: pack, device: device)
            let cg = try runtime.renderStill(size: CGSize(width: 480, height: 300), time: 8,
                                             clicks: pack.manifest.interactive.contains("click") ? [(SIMD2(0.55, 0.5), 1.5)] : [])
            runtime.detach()
            try? OffscreenRenderer.writePNG(cg, to: url)
            thumbnails[pack.id] = NSImage(cgImage: cg, size: NSSize(width: 240, height: 150))
        } catch {
            NSLog("Halcyon: preview failed for %@: %@", pack.id, "\(error)")
        }
    }

    /// Built-ins: cached per version. Folder packs: also re-render when the entry file changes.
    private func isCacheFresh(_ url: URL, for pack: WallpaperPack) -> Bool {
        guard let folder = pack.folder else { return true }
        let date = { (u: URL) in try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        guard let cached = date(url), let changed = date(folder.appendingPathComponent(pack.manifest.entry)) else { return false }
        return cached >= changed
    }

    func importFolders(_ urls: [URL]) {
        var imported: [String] = [], failed: [String] = []
        for url in urls {
            do { imported.append(try registry.importPack(from: url).manifest.name) }
            catch { failed.append("\(url.lastPathComponent): \(error)") }
        }
        packs = registry.packs
        message = failed.isEmpty ? "Imported \(imported.joined(separator: ", "))" : "Couldn't import: \(failed.joined(separator: "; "))"
        renderMissingThumbnails()
    }

    func remove(_ pack: WallpaperPack) {
        do {
            try registry.removeUserPack(pack)
            thumbnails[pack.id] = nil
            packs = registry.packs
            message = "Moved “\(pack.manifest.name)” to the Trash"
        } catch { message = "\(error)" }
    }
}

struct GalleryView: View {
    @ObservedObject var model: GalleryModel
    @State private var dropTargeted = false
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 16)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.packs) { pack in
                        card(pack)
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Image(systemName: "square.and.arrow.down")
                Text(model.message ?? "Drop a .halcyon folder here to add a wallpaper")
                    .lineLimit(2)
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20).padding(.vertical, 10)
        }
        .frame(minWidth: 560, minHeight: 420)
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 3)
                .opacity(dropTargeted ? 1 : 0).padding(4)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { model.importFolders([url]) }
                }
            }
            return true
        }
    }

    private func card(_ pack: WallpaperPack) -> some View {
        let selected = model.selectedID == pack.id
        return Button {
            model.selectedID = pack.id
            model.onSelect(pack)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.85))
                    if let img = model.thumbnails[pack.id] {
                        Image(nsImage: img).resizable().aspectRatio(16 / 10, contentMode: .fill)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 3 : 1))
                HStack(spacing: 6) {
                    Text(pack.manifest.name).font(.headline)
                    Spacer()
                    Text(label(for: pack.manifest.type))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                if !pack.manifest.interactive.isEmpty {
                    Text("Interactive: \(pack.manifest.interactive.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if model.registry.isUserPack(pack) {
                Button("Move to Trash", role: .destructive) { model.remove(pack) }
            }
            if let folder = pack.folder {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
        }
    }

    private func label(for type: WallpaperType) -> String {
        switch type {
        case .shader: return "SHADER"
        case .scene: return "SCENE"
        case .video: return "VIDEO"
        case .web: return "WEB"
        }
    }
}

@MainActor
final class GalleryWindowController {
    private var window: NSWindow?
    let model: GalleryModel

    init(registry: WallpaperRegistry) { model = GalleryModel(registry: registry) }

    func show(selected: String?) {
        model.refresh(selected: selected)
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Halcyon Wallpapers"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: GalleryView(model: model))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
