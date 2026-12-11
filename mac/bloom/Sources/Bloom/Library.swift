import AppKit
import Foundation
import SwiftUI

struct Game: Identifiable, Hashable {
    let url: URL
    var info: CartInfo?
    var id: URL { url }

    var title: String { Game.cleanName(url) }
    var platform: Platform { info?.platform ?? Platform.of(url) }
    var codeText: String { info?.code.isEmpty == false ? info!.code : "—" }
    var headerText: String { info?.title.isEmpty == false ? info!.title : "—" }
    var sizeText: String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    /// "Pokemon - Emerald Version (USA, Europe).gba" → "Pokemon - Emerald Version"
    static func cleanName(_ url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if let paren = name.firstIndex(of: "(") { name = String(name[..<paren]) }
        return name.trimmingCharacters(in: .whitespaces)
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var games: [Game] = []
    @Published private(set) var scanning = false
    @Published private(set) var covers: [URL: NSImage] = [:]
    @AppStorage("folders") private var foldersData: Data = Data()

    nonisolated static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bloom", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    nonisolated private static let coverDir = support.appendingPathComponent("Covers", isDirectory: true)
    nonisolated private static let cacheURL = support.appendingPathComponent("library.json")

    private struct CacheEntry: Codable {
        var size: Int
        var modified: Date
        var info: CartInfo?
    }
    private var cache: [String: CacheEntry] = [:]

    var folders: [URL] {
        get {
            let paths = (try? JSONDecoder().decode([String].self, from: foldersData)) ?? []
            if paths.isEmpty {
                return [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/pokemon")]
            }
            return paths.map { URL(fileURLWithPath: $0) }
        }
        set {
            foldersData = (try? JSONEncoder().encode(newValue.map(\.path))) ?? Data()
            objectWillChange.send()
            rescan()
        }
    }

    init() {
        try? FileManager.default.createDirectory(at: Self.coverDir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: Self.cacheURL),
           let c = try? JSONDecoder().decode([String: CacheEntry].self, from: d) {
            cache = c
        }
        rescan()
    }

    func addFolder(_ url: URL) {
        var f = folders
        if !f.contains(url) { f.append(url) }
        folders = f
    }

    func removeFolder(_ url: URL) {
        folders = folders.filter { $0 != url }
    }

    func rescan() {
        guard !scanning else { return }
        scanning = true
        let folders = self.folders
        let cache = self.cache
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var urls: [URL] = []
            for folder in folders {
                guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey],
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let u as URL in e.allObjects where Cart.extensions.contains(u.pathExtension.lowercased()) {
                    urls.append(u)
                }
            }
            var games: [Game] = []
            var newCache: [String: CacheEntry] = [:]
            var covers: [URL: NSImage] = [:]
            for u in urls {
                let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = rv?.fileSize ?? 0, modified = rv?.contentModificationDate ?? .distantPast
                let info: CartInfo?
                if let c = cache[u.path], c.size == size, c.modified == modified {
                    info = c.info
                } else {
                    info = Cart.read(u)
                }
                newCache[u.path] = CacheEntry(size: size, modified: modified, info: info)
                games.append(Game(url: u, info: info))
                if let img = NSImage(contentsOf: Library.coverURL(for: u)) { covers[u] = img }
            }
            games.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            let result = games, resultCache = newCache
            nonisolated(unsafe) let resultCovers = covers
            await MainActor.run {
                self.games = result
                self.cache = resultCache
                self.covers = resultCovers
                self.scanning = false
                if let d = try? JSONEncoder().encode(resultCache) { try? d.write(to: Self.cacheURL) }
            }
        }
    }

    // MARK: covers

    nonisolated private static func stableKey(_ u: URL) -> String {
        // FNV-1a of the path: stable across launches, unlike hashValue.
        var h: UInt64 = 0xcbf29ce484222325
        for b in u.path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
    nonisolated static func coverURL(for u: URL) -> URL { coverDir.appendingPathComponent(stableKey(u) + ".png") }

    func setCover(_ image: URL, for game: Game) {
        guard let img = NSImage(contentsOf: image), let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: Self.coverURL(for: game.url))
        covers[game.url] = NSImage(contentsOf: Self.coverURL(for: game.url))
    }

    func clearCover(for game: Game) {
        try? FileManager.default.removeItem(at: Self.coverURL(for: game.url))
        covers[game.url] = nil
    }
}
