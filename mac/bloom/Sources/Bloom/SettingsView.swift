import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            DisplaySettings().tabItem { Label("Display", systemImage: "display") }
            ControlsSettings().tabItem { Label("Controls", systemImage: "gamecontroller") }
        }
        .frame(width: 540, height: 480)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var library: Library
    @AppStorage(Pref.dataPath) private var dataPath = ""
    @State private var picked: URL?

    var body: some View {
        Form {
            Section("Game folders") {
                List(selection: $picked) {
                    ForEach(library.folders, id: \.self) { f in
                        Label(f.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "folder")
                            .tag(f)
                    }
                }
                .frame(height: 110)
                HStack {
                    Button("Add…") { chooseFolder(library) }
                    Button("Remove") { if let p = picked { library.removeFolder(p) } }.disabled(picked == nil)
                    Spacer()
                    Button("Rescan") { library.rescan() }
                }
            }
            Section("Saves and states") {
                LabeledContent("Folder") {
                    Text(Pref.data.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Choose…") {
                        let p = NSOpenPanel()
                        p.canChooseDirectories = true
                        p.canChooseFiles = false
                        p.canCreateDirectories = true
                        p.message = "Choose the folder for saves, save states and the companion's settings"
                        if p.runModal() == .OK, let u = p.url { dataPath = u.path }
                    }
                    Button("Use Default") { dataPath = "" }.disabled(dataPath.isEmpty)
                    Spacer()
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: Pref.data, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([Pref.data])
                    }
                }
                Text("Battery saves, save states and the companion's settings live here, shared by every game. "
                     + "Each save is backed up before its game opens.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct DisplaySettings: View {
    @AppStorage(Pref.fullscreen) private var fullscreen = false
    // Read by the player (Player/CompanionHost.swift, Player/GameView.swift) from Bloom's own settings.
    @AppStorage("companionView") private var companionView = "window"
    @AppStorage("dsLayout") private var dsLayout = 0

    var body: some View {
        Form {
            Section {
                Toggle("Start games in full screen", isOn: $fullscreen)
                Text("The game keeps its own shape at any window size, drawn sharp with Metal. ⌃⌘F switches full screen while a game runs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Companion") {
                Picker("Companion view", selection: $companionView) {
                    Text("Window").tag("window")
                    Text("Side panel").tag("panel")
                }
                Text(companionView == "panel"
                     ? "The companion slides in on the right while your buttons keep playing the game. Its padlock locks it beside the game. C, ⌘K or the controller's Xbox / Home button opens it."
                     : "The companion opens in the middle, over the dimmed game (beside it when the window has room, as in full screen on a wide display), and your buttons work it: the D-pad moves, A picks, L and R change tabs, B goes back, START closes. C, ⌘K or the controller's Xbox / Home button opens it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("DS games") {
                Picker("DS layout", selection: $dsLayout) {
                    Text("One screen").tag(0)
                    Text("Side by side").tag(3)
                    Text("Large + small").tag(5)
                    Text("Picture in picture").tag(6)
                    Text("Stacked").tag(4)
                    Text("Two windows").tag(7)
                }
                Text("One screen: the game fills the window, its touch screen floats in when the game wants it (the X menu, naming), and a battle's FIGHT, BAG, POKéMON and RUN sit over the game, picked with the D-pad and A. T or LT brings the touch screen up yourself. Two windows gives the touch screen a window of its own, for a second display. Drag the gap between two screens to make one bigger.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Every game starts in this layout. G or RT steps to the next one while you play, and that game keeps it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ControlsSettings: View {
    private let keys: [(String, String)] = [
        ("D-pad", "Arrow keys"), ("A  B", "Z  X"), ("X  Y", "Tab  F"),
        ("L  R", "Q  E"), ("Start  Select", "Return  Delete"),
        ("Fast-forward (held)", "Space"), ("Save / load state", "⌘S  ⌘L"),
        ("Full screen", "⌃⌘F"), ("Companion", "C  or  ⌘K"), ("Quit game", "⌘Q"),
        ("DS: touch screen, next layout", "T  G"),
        ("3DS: circle pad", "Arrow keys"), ("3DS: D-pad", "I  J  K  L"),
        ("3DS: ZL  ZR  HOME", "1  2  H"),
        ("Controller: A  B", "B  A (right and bottom buttons)"), ("Controller: X  Y", "Y  X"),
        ("Controller: Start  Select", "Menu  View"), ("Controller: fast-forward", "Right stick press"),
        ("Controller: companion", "Xbox button"), ("Controller: DS touch screen, next layout", "LT  RT"),
        ("Controller: 3DS circle pad, HOME", "Left stick, Xbox button"),
    ]

    var body: some View {
        Form {
            Section("Controller") {
                Text("Xbox, PlayStation and other controllers work as they connect: the right face button is the game's A, the bottom one B, Menu is START and Options SELECT. On a DS or 3DS game, click or drag on the bottom screen to touch it.")
                    .foregroundStyle(.secondary)
            }
            Section("Keyboard") {
                ForEach(keys, id: \.0) { k in
                    LabeledContent(k.0) { Text(k.1).monospaced() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
