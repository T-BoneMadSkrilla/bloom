import CryptoKit
import Foundation

/// A 3DS game: Azahar (libpk_n3ds) runs it on its own thread and draws straight into the view's Metal layer through
/// MoltenVK. Its saves live in Azahar's emulated SD card under <data>/n3ds, backed up before each start.
final class N3dsSession: GameSession {
    let rom: URL
    let user: URL
    let state: URL
    let backups: URL
    var onStopped: (() -> Void)?
    /// Why the game stopped on its own, for the exit code (0 = it was asked to).
    private(set) var failure: Int32 = 0
    private var programId = ""

    init(rom: URL, data: URL) {
        self.rom = rom
        let name = rom.deletingPathExtension().lastPathComponent
        user = data.appendingPathComponent("n3ds", isDirectory: true)
        let states = data.appendingPathComponent("states", isDirectory: true)
        backups = data.appendingPathComponent("saves/backups", isDirectory: true)
        for d in [user, states, backups] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        state = states.appendingPathComponent(name + ".3ds.ss")
    }

    /// Checks the cart and backs its save up; the game itself starts with run(), once the view has a layer.
    func prepare() -> Int32 {
        _ = user.path.withCString { pkn3_init($0) }
        var out = [CChar](repeating: 0, count: 512)
        guard rom.path.withCString({ pkn3_probe($0, &out, Int32(out.count)) }) else { return 2 }
        let fields = String(cString: out).split(separator: "\t", omittingEmptySubsequences: false)
        let status = Int(fields.first ?? "") ?? -1
        if status == 8 {
            FileHandle.standardError.write("Bloom: this 3DS game is encrypted. Bloom plays decrypted games only.\n".data(using: .utf8)!)
            return 3
        }
        guard status == 0 else { return 2 }
        programId = fields.count > 1 ? String(fields[1]) : ""
        guard backupSave() else {
            FileHandle.standardError.write("Bloom: the save couldn't be backed up, so the game stays closed\n".data(using: .utf8)!)
            return 2
        }
        return 0
    }

    func run() {
        let t = Thread { [weak self] in
            guard let self else { return }
            let r = self.rom.path.withCString { pkn3_run($0, 0) }
            self.failure = r
            if r != 0 { FileHandle.standardError.write("Bloom: the 3DS game stopped (\(r))\n".data(using: .utf8)!) }
            RunLoop.main.perform(inModes: [.common]) { self.onStopped?() }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        t.qualityOfService = .userInteractive
        t.name = "Bloom 3DS"
        t.stackSize = 8 << 20
        t.start()
    }

    func stop() { pkn3_stop() }

    func saveState(_ done: @escaping (Bool) -> Void) {
        let path = state.path
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = path.withCString { pkn3_save_state($0) }
            DispatchQueue.main.async { done(ok) }
        }
    }

    func loadState(_ done: @escaping (Bool) -> Void) {
        let path = state.path
        guard FileManager.default.fileExists(atPath: path) else { return done(false) }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let ok = backupSave() && path.withCString { pkn3_load_state($0) }
            DispatchQueue.main.async { done(ok) }
        }
    }

    func setFastForward(_ on: Bool) { pkn3_set_speed(on ? 0 : 100) }

    // MARK: save backups

    /// The game's save folder on the emulated SD card.
    private var saveFolder: URL? {
        guard programId.count == 16 else { return nil }
        let zeros = String(repeating: "0", count: 32)
        return user.appendingPathComponent("sdmc/Nintendo 3DS/\(zeros)/\(zeros)/title")
            .appendingPathComponent(String(programId.prefix(8)))
            .appendingPathComponent(String(programId.suffix(8)))
            .appendingPathComponent("data")
    }

    /// A copy of the save folder into backups/ when it differs from the newest copy, the newest 10 kept. No save yet
    /// is nothing to back up.
    private func backupSave() -> Bool {
        let fm = FileManager.default
        guard let folder = saveFolder, fm.fileExists(atPath: folder.path) else { return true }
        guard let digest = Self.digest(of: folder) else { return false }
        let name = rom.deletingPathExtension().lastPathComponent
        let mine = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(name + ".") && $0.pathExtension == "3dssave" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let newest = mine.last, Self.digest(of: newest) == digest { return true }
        let copy = backups.appendingPathComponent("\(name).\(Clock.stamp()).3dssave", isDirectory: true)
        guard (try? fm.copyItem(at: folder, to: copy)) != nil else { return false }
        for old in (mine + [copy]).dropLast(10) { try? fm.removeItem(at: old) }
        return true
    }

    private static func digest(of folder: URL) -> String? {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        else { return nil }
        var hash = SHA256()
        let paths = files.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.path < $1.path }
        for file in paths {
            guard let data = try? Data(contentsOf: file) else { return nil }
            hash.update(data: Data(file.path.dropFirst(folder.path.count).utf8))
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
