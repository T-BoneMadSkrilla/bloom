import AppKit

// Bloom Player: one game in one window, started by Bloom (or by hand).
//   Bloom Player <rom> [--data <folder>]
// The folder holds saves/ (and their backups) and states/. BLOOM_TITLE names the window, BLOOM_FULLSCREEN=1 opens it
// full screen. Exit codes: 0 closed, 2 the game wouldn't open, 64 bad arguments.

final class PlayerDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let emulator: Emulator
    private var window: NSWindow!
    private var signals: DispatchSourceSignal?
    private var stopped = false
    private var terminating = false

    init(emulator: Emulator) {
        self.emulator = emulator
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard emulator.start() else {
            FileHandle.standardError.write("Bloom: couldn't open \(emulator.rom.path)\n".data(using: .utf8)!)
            exit(2)
        }
        let (w, h) = startSize()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = ProcessInfo.processInfo.environment["BLOOM_TITLE"]
            ?? emulator.rom.deletingPathExtension().lastPathComponent
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentAspectRatio = NSSize(width: w, height: h)
        window.delegate = self
        let view = GameView(frame: window.contentView!.bounds, emulator: emulator)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        if ProcessInfo.processInfo.environment["BLOOM_FULLSCREEN"] == "1" { window.toggleFullScreen(nil) }
        NSApp.activate(ignoringOtherApps: true)

        emulator.onStopped = { [weak self] in
            guard let self else { return }
            self.stopped = true
            if self.terminating {
                NSApp.reply(toApplicationShouldTerminate: true)
            } else {
                NSApp.terminate(nil)
            }
        }
        // Bloom's STOP: the save finished first, then the same exit as Cmd-Q. NSApp.terminate can't be called from
        // here: its wait for the save would block the main queue the handler runs on.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in self?.emulator.stop() }
        source.resume()
        signals = source
    }

    /// Four times the game's size (two for a DS's two screens), so it opens sharp.
    private func startSize() -> (CGFloat, CGFloat) {
        switch emulator.platform {
        case .nds: return (512, 768)
        case .gb: return (640, 576)
        default: return (960, 640)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if stopped { return .terminateNow }
        terminating = true
        emulator.stop()
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: menu actions

    @objc func saveState(_ sender: Any?) {
        emulator.saveState { [weak self] ok in self?.notice(ok ? "State saved" : "State couldn't be saved") }
    }

    @objc func loadState(_ sender: Any?) {
        emulator.loadState { [weak self] ok in self?.notice(ok ? "State loaded" : "No state to load") }
    }

    private func notice(_ text: String) {
        window.subtitle = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.window.subtitle == text { self?.window.subtitle = "" }
        }
    }
}

func buildMenu(_ target: PlayerDelegate) -> NSMenu {
    let bar = NSMenu()
    let appItem = NSMenuItem()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Hide Bloom Player", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "Quit Game", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    bar.addItem(appItem)

    let gameItem = NSMenuItem()
    let gameMenu = NSMenu(title: "Game")
    let save = gameMenu.addItem(withTitle: "Save State", action: #selector(PlayerDelegate.saveState(_:)), keyEquivalent: "s")
    save.target = target
    let load = gameMenu.addItem(withTitle: "Load State", action: #selector(PlayerDelegate.loadState(_:)), keyEquivalent: "l")
    load.target = target
    gameItem.submenu = gameMenu
    bar.addItem(gameItem)

    let viewItem = NSMenuItem()
    let viewMenu = NSMenu(title: "View")
    let full = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
                                keyEquivalent: "f")
    full.keyEquivalentModifierMask = [.control, .command]
    viewItem.submenu = viewMenu
    bar.addItem(viewItem)

    let windowItem = NSMenuItem()
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowItem.submenu = windowMenu
    bar.addItem(windowItem)
    return bar
}

var args = Array(CommandLine.arguments.dropFirst())
var data = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Bloom/Data", isDirectory: true)
var romPath: String?
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--data", !args.isEmpty {
        data = URL(fileURLWithPath: args.removeFirst(), isDirectory: true)
    } else {
        romPath = a
    }
}
guard let romPath else {
    FileHandle.standardError.write("usage: Bloom Player <rom> [--data <folder>]\n".data(using: .utf8)!)
    exit(64)
}

let app = NSApplication.shared
let player = PlayerDelegate(emulator: Emulator(rom: URL(fileURLWithPath: romPath), data: data))
app.delegate = player
app.setActivationPolicy(.regular)
app.mainMenu = buildMenu(player)
app.run()
