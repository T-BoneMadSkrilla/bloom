import AppKit
import SwiftUI

/// ROMs opened from Finder ("Open With", or dropped on the icon) play.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        Task { @MainActor in
            Launcher.shared.play(Game(url: url, info: Cart.read(url)))
        }
    }
}

@main
struct BloomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var library: Library
    @StateObject private var launcher = Launcher.shared

    init() {
        Pref.registerDefaults()
        _library = StateObject(wrappedValue: Library())
    }

    var body: some Scene {
        Window("Bloom", id: "library") {
            LibraryView()
                .environmentObject(library)
                .environmentObject(launcher)
                .tint(Color(red: 0.98, green: 0.76, blue: 0.18))
        }
        .defaultSize(width: 980, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Bloom") { showAbout() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Game Folder…") { chooseFolder(library) }.keyboardShortcut("o")
                Button("Rescan Library") { library.rescan() }.keyboardShortcut("r")
            }
            CommandMenu("Game") {
                Button("Stop Game") { launcher.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(launcher.running == nil)
                Divider()
                Button("Show Saves") {
                    try? FileManager.default.createDirectory(at: Pref.data, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Pref.data)
                }
                Button("Show Logs") { NSWorkspace.shared.open(Launcher.logDir) }
            }
        }

        Settings {
            SettingsView()
                .environmentObject(library)
        }
    }

    private func showAbout() {
        let credits = NSMutableAttributedString(string:
            "Pokémon games from Game Boy to DS on the Mac, with PokeDaisy's live companion.\n\n"
            + "Based on PokeDaisy by Lidor Itzhari - https://pokedaisy.com\n"
            + "Bloom is a fork, not PokeDaisy: report Bloom problems to Bloom.\n\n"
            + "Free software under the GNU General Public License, version 3, with PokeDaisy's additional term (NOTICE). "
            + "No games, BIOS or game art are included.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "Bloom"])
        NSApp.activate(ignoringOtherApps: true)
    }
}
