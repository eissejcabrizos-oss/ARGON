import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

@main struct LeviCompanionApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}

struct World: Identifiable {
    let url: URL
    let name: String
    var id: String { url.path }
}

@MainActor final class Store: ObservableObject {
    @Published var packs: [URL] = []
    @Published var worlds: [World] = []
    @Published var backups: [URL] = []
    @Published var message: String?
    @Published var busy = false

    private let fm = FileManager.default
    private var docs: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var packDir: URL { docs.appendingPathComponent("Packs") }
    private var backupDir: URL { docs.appendingPathComponent("Backups") }
    private var folder: URL?
    static let types = ["mcpack", "mcaddon", "mcworld", "mctemplate"]

    init() {
        try? fm.createDirectory(at: packDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        restoreFolder()
        refresh()
    }

    func refresh() {
        packs = list(packDir)
        backups = list(backupDir)
        worlds = findWorlds()
    }

    private func list(_ dir: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard Self.types.contains(url.pathExtension.lowercased()) else {
            message = "Choose a .mcpack, .mcaddon, .mcworld or .mctemplate file."
            return
        }
        let target = packDir.appendingPathComponent(url.lastPathComponent)
        guard !fm.fileExists(atPath: target.path) else {
            message = "A file with that name is already in the library."
            return
        }
        do { try fm.copyItem(at: url, to: target) } catch { message = error.localizedDescription }
        refresh()
    }

    func delete(_ url: URL) {
        do { try fm.removeItem(at: url) } catch { message = error.localizedDescription }
        refresh()
    }

    func connect(_ url: URL) {
        folder?.stopAccessingSecurityScopedResource()
        guard url.startAccessingSecurityScopedResource() else {
            message = "iOS did not grant access to that folder."
            return
        }
        folder = url
        if let data = try? url.bookmarkData() { UserDefaults.standard.set(data, forKey: "mcFolder") }
        refresh()
        if worlds.isEmpty { message = "No worlds found. Pick the Minecraft folder under On My iPhone." }
    }

    private func restoreFolder() {
        guard let data = UserDefaults.standard.data(forKey: "mcFolder") else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return }
        folder = url
        if stale, let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: "mcFolder") }
    }

    private func findWorlds() -> [World] {
        guard let folder else { return [] }
        let paths = ["games/com.mojang/minecraftWorlds", "com.mojang/minecraftWorlds", "minecraftWorlds"]
        for path in paths {
            let found = list(folder.appendingPathComponent(path)).map { url -> World in
                let name = try? String(contentsOf: url.appendingPathComponent("levelname.txt"), encoding: .utf8)
                return World(url: url, name: name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.lastPathComponent)
            }
            if !found.isEmpty { return found }
        }
        return []
    }

    func backup(_ world: World) {
        let safe = world.name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let stamp = Int(Date().timeIntervalSince1970)
        let target = backupDir.appendingPathComponent("\(safe)-\(stamp).mcworld")
        let source = world.url
        busy = true
        Task {
            do {
                try await Task.detached {
                    try FileManager.default.zipItem(at: source, to: target, shouldKeepParent: false)
                }.value
                message = "Backup saved."
            } catch {
                try? fm.removeItem(at: target)
                message = error.localizedDescription
            }
            busy = false
            refresh()
        }
    }
}

struct RootView: View {
    @StateObject private var store = Store()
    @State private var picking = false
    @State private var pickingFolder = false

    var body: some View {
        NavigationStack {
            List {
                Section("Library") {
                    ForEach(store.packs, id: \.self) { fileRow($0) }
                    Button("Import pack or world") { pickingFolder = false; picking = true }
                }
                Section("Minecraft worlds") {
                    ForEach(store.worlds) { world in
                        HStack {
                            Text(world.name)
                            Spacer()
                            Button("Back up") { store.backup(world) }
                                .buttonStyle(.borderless)
                                .disabled(store.busy)
                        }
                    }
                    Button("Connect Minecraft folder") { pickingFolder = true; picking = true }
                }
                Section("Backups") { ForEach(store.backups, id: \.self) { fileRow($0) } }
            }
            .navigationTitle("Levi Companion")
            .overlay { if store.busy { ProgressView() } }
            .refreshable { store.refresh() }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: pickingFolder ? [.folder] : [.item]) { result in
                switch result {
                case .success(let url): pickingFolder ? store.connect(url) : store.importFile(url)
                case .failure(let error): store.message = error.localizedDescription
                }
            }
            .alert(store.message ?? "", isPresented: Binding(
                get: { store.message != nil },
                set: { if !$0 { store.message = nil } })) { Button("OK") {} }
        }
    }

    private func fileRow(_ url: URL) -> some View {
        HStack {
            Text(url.lastPathComponent)
            Spacer()
            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
        }
        .swipeActions { Button("Delete", role: .destructive) { store.delete(url) } }
    }
}
