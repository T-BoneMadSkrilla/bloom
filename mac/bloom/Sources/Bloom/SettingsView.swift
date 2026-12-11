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
    @AppStorage(Pref.windowSize) private var windowSize = "1280x800"

    var body: some View {
        Form {
            Toggle("Start games in full screen", isOn: $fullscreen)
            Picker("Window size", selection: $windowSize) {
                Text("1024×768 (4:3)").tag("1024x768")
                Text("1280×800 (16:10)").tag("1280x800")
                Text("1280×720 (16:9)").tag("1280x720")
                Text("1920×1080 (16:9)").tag("1920x1080")
            }
            .disabled(fullscreen)
            Text("A wider window gives EXPAND room to draw the map past the game's edges. F11 switches full screen while a game runs. Changes apply the next time a game starts.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct ControlsSettings: View {
    private let keys: [(String, String)] = [
        ("D-pad", "Arrow keys"), ("A  B", "Z  X"), ("X  Y", "Tab  F"),
        ("L  R", "Q  E"), ("L2  R2", "1  2"), ("Start  Select", "Return  Delete"),
        ("Fast-forward (held)", "Space"), ("Rewind (held)", "R"),
        ("Save / load state", "F2  F4"), ("Full screen", "F11"), ("Menu", "Escape"),
    ]

    var body: some View {
        Form {
            Section("Controller") {
                Text("Xbox, PlayStation and other controllers work as they connect. The game's X opens the companion, L3 the quick menu; START + SELECT (or Escape) opens the player's menu with save states, rewind and the companion's full settings.")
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
