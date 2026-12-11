import AppKit
import Foundation
import SwiftUI

/// The settings games launch with (Settings window).
enum Pref {
    static let fullscreen = "fullscreen"
    static let dataPath = "dataPath"

    static func registerDefaults() {}

    static var defaultData: URL { Library.support.appendingPathComponent("Data", isDirectory: true) }

    /// The player's DATA folder: saves, states, its settings and the companion's.
    static var data: URL {
        let p = UserDefaults.standard.string(forKey: dataPath) ?? ""
        return p.isEmpty ? defaultData : URL(fileURLWithPath: p)
    }
}

@MainActor
final class Launcher: ObservableObject {
    static let shared = Launcher()

    @Published private(set) var running: Game?
    @Published var failure: Failure?
    private var process: Process?
    private var stopping = false

    struct Failure: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let log: URL
    }

    static let logDir: URL = {
        let u = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Bloom", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    /// The player: Bloom Player inside Bloom.app (PokeDaisy's engines in a Metal window), or BLOOM_PLAYER when run
    /// outside a bundle.
    static var player: URL? {
        if let p = ProcessInfo.processInfo.environment["BLOOM_PLAYER"] { return URL(fileURLWithPath: p) }
        let u = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/Bloom Player.app/Contents/MacOS/Bloom Player")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }

    func play(_ game: Game, fullscreen: Bool? = nil) {
        guard running == nil else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard game.platform.playable else {
            failure = Failure(title: "3DS games aren't playable yet",
                              message: "Bloom plays Game Boy, GBA and DS games so far. 3DS support (Azahar) is next.",
                              log: Self.logDir)
            return
        }
        guard let player = Self.player else {
            failure = Failure(title: "Bloom's player is missing",
                              message: "Bloom Player wasn't found inside the app. Rebuild with mac/bloom/build.sh.",
                              log: Self.logDir)
            return
        }
        let d = UserDefaults.standard
        let data = Pref.data
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        var env = ProcessInfo.processInfo.environment
        env["BLOOM_TITLE"] = game.title
        if fullscreen ?? d.bool(forKey: Pref.fullscreen) { env["BLOOM_FULLSCREEN"] = "1" }

        let safe = game.title.replacingOccurrences(of: "/", with: "-")
        let log = Self.logDir.appendingPathComponent("\(safe).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let out = try? FileHandle(forWritingTo: log)

        let p = Process()
        p.executableURL = player
        p.arguments = [game.url.path, "--data", data.path]
        p.environment = env
        p.currentDirectoryURL = data
        p.standardOutput = out
        p.standardError = out
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus, reason = proc.terminationReason
            Task { @MainActor in self?.ended(game, status: status, reason: reason, log: log) }
        }
        do {
            try p.run()
            process = p
            running = game
            stopping = false
        } catch {
            failure = Failure(title: "Couldn't start \(game.title)", message: error.localizedDescription, log: log)
        }
    }

    /// SIGTERM: the player writes the battery save back before it quits.
    func stop() {
        stopping = true
        process?.terminate()
    }

    private func ended(_ game: Game, status: Int32, reason: Process.TerminationReason, log: URL) {
        process = nil
        running = nil
        if stopping { return }
        let why: String?
        if reason == .uncaughtSignal {
            why = "The player crashed (signal \(status))."
        } else {
            switch status {
            case 0: why = nil
            case 2: why = "The game couldn't be opened, or its save couldn't be backed up."
            default: why = "The player exited with code \(status)."
            }
        }
        if let why {
            failure = Failure(title: "\(game.title) stopped", message: why, log: log)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
