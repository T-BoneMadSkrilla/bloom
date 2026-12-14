import AppKit
import GameController
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            DisplaySettings().tabItem { Label("Display", systemImage: "display") }
            ControlsSettings().tabItem { Label("Controls", systemImage: "gamecontroller") }
        }
        .frame(width: 640, height: 600)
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

/// BUTTON MAPPING (Bindings.swift): a key and a controller button per control. A game picks the change up the next
/// time its window comes forward.
struct ControlsSettings: View {
    @State private var bindings = Bindings.load()
    @StateObject private var listener = BindingListener()

    private let fixed: [(String, String)] = [
        ("Save / load state", "⌘S  ⌘L"), ("Full screen", "⌃⌘F"), ("Companion", "⌘K"), ("Quit game", "⌘Q"),
        ("Close the companion", "Escape"), ("D-pad / circle pad", "Controller's left stick"),
        ("DS / 3DS touch screen", "Click or drag on it"),
    ]

    var body: some View {
        Form {
            Section {
                Text("Click a key or a button, then press the one you want. Escape cancels. Right-click to clear one or put it back. Xbox, PlayStation, Switch Pro and other controllers work as they connect; their buttons are named here by the Xbox pad's.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Control.Group.allCases, id: \.self) { group in
                Section {
                    ForEach(Control.allCases.filter { $0.group == group }) { c in row(c) }
                } header: {
                    HStack {
                        Text(group.rawValue)
                        Spacer()
                        Text("Keyboard").frame(width: 120)
                        Text("Controller").frame(width: 150)
                    }
                }
            }
            Section("Always") {
                ForEach(fixed, id: \.0) { f in LabeledContent(f.0) { Text(f.1) } }
            }
            Section {
                Button("Restore Defaults") {
                    listener.stop()
                    Bindings.reset()
                    bindings = Bindings.load()
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { listener.stop() }
    }

    private func row(_ c: Control) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title)
                if let note = c.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            cell(c, pad: false).frame(width: 120)
            cell(c, pad: true).frame(width: 150)
        }
    }

    private func cell(_ c: Control, pad: Bool) -> some View {
        let listening = listener.target?.control == c && listener.target?.pad == pad
        let name = pad ? bindings.pad(c)?.title : bindings.key(c).map(KeyName.of)
        return Button {
            listener.listen(for: c, pad: pad) { key, button in
                if pad { bindings.setPad(button, for: c) } else { bindings.setKey(key, for: c) }
                bindings.save()
            }
        } label: {
            Text(listening ? (pad ? "Press a button…" : "Press a key…") : name ?? "None")
                .foregroundStyle(listening ? Color.accentColor : name == nil ? .secondary : .primary)
                .frame(maxWidth: .infinity)
        }
        .contextMenu {
            Button("Clear") {
                if pad { bindings.setPad(nil, for: c) } else { bindings.setKey(nil, for: c) }
                bindings.save()
            }
            Button("Default") {
                if pad { bindings.setPad(c.defaultPad, for: c) } else { bindings.setKey(c.defaultKey, for: c) }
                bindings.save()
            }
        }
    }
}

/// Waits for the next key (any key but Escape, which cancels; Shift, Control and Option count) or controller button.
@MainActor
final class BindingListener: ObservableObject {
    struct Target: Equatable { let control: Control; let pad: Bool }
    @Published private(set) var target: Target?
    private var monitor: Any?
    private var timer: Timer?
    private var done: ((UInt16?, PadButton?) -> Void)?
    private var heldAtStart = Set<PadButton>()

    func listen(for control: Control, pad: Bool, done: @escaping (UInt16?, PadButton?) -> Void) {
        stop()
        target = Target(control: control, pad: pad)
        self.done = done
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.stop()
                return nil
            }
            guard !pad else { return nil }
            if event.type == .flagsChanged, !KeyName.modifiers.contains(event.keyCode) { return event }
            self.finish(key: event.keyCode, button: nil)
            return nil
        }
        guard pad else { return }
        let gamepad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad
        // Home, Menu and View are the game's while listening, not Launchpad's.
        for b in [gamepad?.buttonHome, gamepad?.buttonMenu, gamepad?.buttonOptions] { b?.preferredSystemGestureState = .disabled }
        heldAtStart = Set(PadButton.allCases.filter { gamepad.map($0.isPressed) == true })
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPad() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func pollPad() {
        guard let gamepad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad
        else { return }
        let down = Set(PadButton.allCases.filter { $0.isPressed(gamepad) })
        heldAtStart.formIntersection(down)
        if let pressed = PadButton.allCases.first(where: { down.contains($0) && !heldAtStart.contains($0) }) {
            finish(key: nil, button: pressed)
        }
    }

    private func finish(key: UInt16?, button: PadButton?) {
        let done = self.done
        stop()
        done?(key, button)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
        timer = nil
        target = nil
        done = nil
    }
}
