import AppKit
import BloomShared
import Foundation

/// The engine's reads for the companion's Kotlin code (pk_api: safe from any thread, it takes the core lock).
final class GameReads: NSObject, BloomReads {
    func read(addr: Int64, len: Int32) -> Data? {
        guard len > 0 else { return Data() }
        var data = Data(count: Int(len))
        let ok = data.withUnsafeMutableBytes { pk_api_read(UInt32(truncatingIfNeeded: addr), $0.bindMemory(to: UInt8.self).baseAddress, len) }
        return ok ? data : nil
    }

    func romCode() -> String? {
        var out = [CChar](repeating: 0, count: 5)
        return pk_api_rom_code(&out) ? String(cString: out) : nil
    }

    func romSize() -> Int64 { pk_api_rom_size() }
    func platform() -> Int32 { pk_api_platform() }

    func romRead(off: Int64, len: Int32) -> Data? {
        guard len > 0 else { return Data() }
        var data = Data(count: Int(len))
        let ok = data.withUnsafeMutableBytes { pk_api_rom_read(off, $0.bindMemory(to: UInt8.self).baseAddress, len) }
        return ok ? data : nil
    }
}

// What BloomCompanion.sampleJson writes (shared/src/macosMain/.../BloomCompanion.kt).
struct Snapshot: Decodable {
    var connected = false
    var error: String?
    var unsupported = false
    var blocked = false
    var game: String?
    var location = ""
    var money: Int64?
    var inBattle = false
    var isDouble = false
    var isTrainer: Bool?
    var party: [Mon] = []
    var battlePlayer: [Mon] = []
    var battleOpponent: [Mon] = []
    var enemyParty: [Mon] = []
    var enemyActive = -1
    var items: [Item] = []
}

struct Mon: Decodable, Hashable {
    var species: Int
    var name: String
    var speciesName: String
    var level: Int
    var hp: Int
    var maxHp: Int
    var status: String
    var types: [String]
    var egg: Bool
    var shiny: Bool
    var gender: Int
    var item: String?
    var ability: String?
    var moves: [Move]
    var weak: [Matchup]
    var resist: [Matchup]
    var immune: [Matchup]
}

struct Move: Decodable, Hashable {
    var name: String
    var type: String
    var pp: Int
    var maxPp: Int
    var power: Int
    var vs: [Versus]
}

struct Versus: Decodable, Hashable {
    var foe: String
    var label: String
    var pct: Int
}

struct Matchup: Decodable, Hashable {
    var type: String
    var label: String
    var pct: Int
}

struct Item: Decodable, Hashable {
    var id: Int
    var name: String
    var qty: Int
    var pocket: Int
}

/// The companion's state for SwiftUI: a sample a second, decoded on its own queue (one at a time: the sampler isn't
/// reentrant), published on the main thread.
@MainActor
final class CompanionModel: ObservableObject {
    @Published private(set) var snapshot = Snapshot(error: "Starting…")
    @Published private(set) var icons: [Int: NSImage] = [:]

    // What's open, so the buttons can move it as well as the mouse.
    enum Tab: String, CaseIterable, Identifiable {
        case party = "PARTY", battle = "BATTLE", bag = "BAG"
        var id: String { rawValue }
    }
    @Published var tab = Tab.party
    @Published var cursor = 0
    @Published var picked: Mon?
    /// Closes the companion (B with nothing left to go back from, or START).
    var close: (() -> Void)?
    /// The side panel's padlock: locked beside the game, or sliding over it.
    @Published var isPanel = false
    @Published var panelLocked = false
    var toggleLock: (() -> Void)?

    private let queue = DispatchQueue(label: "Bloom companion", qos: .utility)
    private var timer: Timer?
    private var busy = false
    private var asked = Set<Int>()

    /// The rows the cursor moves over on the open tab.
    var rowCount: Int {
        switch tab {
        case .party: return snapshot.party.count
        case .bag: return snapshot.items.count
        case .battle: return 0
        }
    }

    /// The window's buttons, the way the game's own menus work them: the D-pad moves, A picks, L / R change tabs,
    /// B goes back and then closes, START closes.
    func press(_ button: CompanionButton) {
        switch button {
        case .up: cursor = max(cursor - 1, 0)
        case .down: cursor = min(cursor + 1, max(rowCount - 1, 0))
        case .l, .left, .r, .right:
            guard picked == nil else { return }
            let all = Tab.allCases, i = all.firstIndex(of: tab) ?? 0
            let step = button == .l || button == .left ? -1 : 1
            tab = all[(i + step + all.count) % all.count]
            cursor = 0
        case .a:
            if tab == .party, picked == nil, snapshot.party.indices.contains(cursor) { picked = snapshot.party[cursor] }
        case .b:
            if picked != nil { picked = nil } else { close?() }
        case .start:
            picked = nil
            close?()
        }
    }

    /// The battle's start and end move the companion to BATTLE and back.
    private func follow(_ was: Snapshot, _ now: Snapshot) {
        guard was.inBattle != now.inBattle else { return }
        if now.inBattle { tab = .battle } else if tab == .battle { tab = .party }
        cursor = 0
        picked = nil
    }

    func start() {
        BloomCompanion.shared.install(reads: GameReads())
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        sample()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        guard !busy else { return }
        busy = true
        queue.async { [weak self] in
            let json = BloomCompanion.shared.sampleJson()
            let snap = (try? JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)))
                ?? Snapshot(error: "The companion couldn't read this game.")
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.follow(self.snapshot, snap)
                self.snapshot = snap
                self.cursor = min(self.cursor, max(self.rowCount - 1, 0))
                self.fetchIcons(snap)
            }
        }
    }

    private static func iconKey(_ m: Mon) -> Int { m.species * 2 + (m.shiny ? 1 : 0) }

    func icon(_ m: Mon) -> NSImage? { icons[Self.iconKey(m)] }

    private func fetchIcons(_ s: Snapshot) {
        let mons = (s.party + s.battlePlayer + s.battleOpponent + s.enemyParty).filter { !$0.egg && $0.species > 0 }
        let wanted = mons.filter { !asked.contains(Self.iconKey($0)) }
        guard !wanted.isEmpty else { return }
        wanted.forEach { asked.insert(Self.iconKey($0)) }
        queue.async { [weak self] in
            var found: [Int: NSImage] = [:]
            for m in wanted {
                guard let png = BloomCompanion.shared.iconPng(species: Int32(m.species), shiny: m.shiny),
                      let image = Self.firstFrame(png) else { continue }
                found[Self.iconKey(m)] = image
            }
            DispatchQueue.main.async { self?.icons.merge(found) { $1 } }
        }
    }

    /// A party icon is two frames, one above the other: the first, square.
    nonisolated private static func firstFrame(_ png: Data) -> NSImage? {
        guard let rep = NSBitmapImageRep(data: png), let cg = rep.cgImage else { return nil }
        let side = min(cg.width, cg.height)
        guard let frame = cg.cropping(to: CGRect(x: 0, y: 0, width: side, height: side)) else { return nil }
        return NSImage(cgImage: frame, size: NSSize(width: side, height: side))
    }
}
