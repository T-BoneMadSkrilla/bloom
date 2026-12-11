import AppKit
import Foundation
import SwiftUI

/// The settings games launch with (Settings window).
enum Pref {
    static let fullscreen = "fullscreen"
    static let windowSize = "windowSize"
    static let dataPath = "dataPath"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [windowSize: "1280x800"])
    }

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

    /// The player: PokeDaisy's SDL host inside Bloom.app, its cores beside it, or BLOOM_PLAYER (a build's
    /// pokedaisy-linux, with POCKET_CORE_DIR) when run outside a bundle.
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
        if fullscreen ?? d.bool(forKey: Pref.fullscreen) {
            env["POCKET_FULLSCREEN"] = "1"
        } else if let size = d.string(forKey: Pref.windowSize), !size.isEmpty {
            env["POCKET_WINDOW"] = size
        }

        let safe = game.title.replacingOccurrences(of: "/", with: "-")
        let log = Self.logDir.appendingPathComponent("\(safe).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let out = try? FileHandle(forWritingTo: log)

        let p = Process()
        p.executableURL = player
        p.arguments = ["--data", data.path, game.url.path]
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
            why = status == 0 ? nil : "The player exited with code \(status)."
        }
        if let why {
            failure = Failure(title: "\(game.title) stopped", message: why, log: log)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
