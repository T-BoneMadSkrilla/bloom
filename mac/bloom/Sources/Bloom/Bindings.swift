import Foundation
import GameController

/// BUTTON MAPPING: which keyboard key and which controller button work each of a game's buttons and Bloom's hotkeys.
/// Settings > Controls changes them; the player reads them as a game's window comes forward. Built into both the library
/// and the player (build.sh), so the two read the same table.
enum Control: String, CaseIterable, Identifiable {
    case up, down, left, right, a, b, x, y, l, r, start, select
    case dsUp, dsDown, dsLeft, dsRight, zl, zr, home
    case fastForward, companion, touchScreen, dsLayout

    var id: String { rawValue }

    var title: String {
        switch self {
        case .up: "Up"
        case .down: "Down"
        case .left: "Left"
        case .right: "Right"
        case .a: "A"
        case .b: "B"
        case .x: "X"
        case .y: "Y"
        case .l: "L"
        case .r: "R"
        case .start: "Start"
        case .select: "Select"
        case .dsUp: "D-pad up"
        case .dsDown: "D-pad down"
        case .dsLeft: "D-pad left"
        case .dsRight: "D-pad right"
        case .zl: "ZL"
        case .zr: "ZR"
        case .home: "HOME"
        case .fastForward: "Fast-forward (held)"
        case .companion: "Companion"
        case .touchScreen: "Touch screen"
        case .dsLayout: "Next DS layout"
        }
    }

    enum Group: String, CaseIterable {
        case buttons = "Game buttons"
        case n3ds = "3DS only"
        case hotkeys = "Hotkeys"
    }

    var group: Group {
        switch self {
        case .dsUp, .dsDown, .dsLeft, .dsRight, .zl, .zr, .home: .n3ds
        case .fastForward, .companion, .touchScreen, .dsLayout: .hotkeys
        default: .buttons
        }
    }

    /// What the row means beyond its name.
    var note: String? {
        switch self {
        case .up: "On a 3DS game these four keys are the circle pad (a controller's is its left stick)"
        case .dsUp: "The 3DS's D-pad (its circle pad is Up / Down / Left / Right)"
        case .companion: "GB, GBA and DS games"
        case .touchScreen: "DS: bring up the touch screen. In GB and GBA games its controller button is L"
        case .dsLayout: "DS: step to the next layout. In GB and GBA games its controller button is R"
        default: nil
        }
    }

    var defaultKey: UInt16? {
        switch self {
        case .up: 126
        case .down: 125
        case .left: 123
        case .right: 124
        case .a: 6        // Z
        case .b: 7        // X
        case .x: 48       // Tab
        case .y: 3        // F
        case .l: 12       // Q
        case .r: 14       // E
        case .start: 36   // Return
        case .select: 51  // Delete
        case .dsUp: 34    // I
        case .dsDown: 40  // K
        case .dsLeft: 38  // J
        case .dsRight: 37 // L
        case .zl: 18      // 1
        case .zr: 19      // 2
        case .home: 4     // H
        case .fastForward: 49 // Space
        case .companion: 8    // C
        case .touchScreen: 17 // T
        case .dsLayout: 5     // G
        }
    }

    /// The game's A is the pad's right face button, as on the consoles.
    var defaultPad: PadButton? {
        switch self {
        case .up, .dsUp: .dpadUp
        case .down, .dsDown: .dpadDown
        case .left, .dsLeft: .dpadLeft
        case .right, .dsRight: .dpadRight
        case .a: .b
        case .b: .a
        case .x: .y
        case .y: .x
        case .l: .lb
        case .r: .rb
        case .start: .menu
        case .select: .options
        case .zl, .touchScreen: .lt
        case .zr, .dsLayout: .rt
        case .home, .companion: .home
        case .fastForward: .r3
        }
    }
}

/// A controller's buttons by their place (Xbox names; a PlayStation or Switch pad's buttons in the same places).
enum PadButton: String, CaseIterable {
    case a, b, x, y, lb, rb, lt, rt, l3, r3, menu, options, home, dpadUp, dpadDown, dpadLeft, dpadRight

    var title: String {
        switch self {
        case .a: "A (bottom)"
        case .b: "B (right)"
        case .x: "X (left)"
        case .y: "Y (top)"
        case .lb: "LB"
        case .rb: "RB"
        case .lt: "LT"
        case .rt: "RT"
        case .l3: "Left stick press"
        case .r3: "Right stick press"
        case .menu: "Menu"
        case .options: "View"
        case .home: "Xbox / Home"
        case .dpadUp: "D-pad up"
        case .dpadDown: "D-pad down"
        case .dpadLeft: "D-pad left"
        case .dpadRight: "D-pad right"
        }
    }

    func element(_ pad: GCExtendedGamepad) -> GCControllerButtonInput? {
        switch self {
        case .a: pad.buttonA
        case .b: pad.buttonB
        case .x: pad.buttonX
        case .y: pad.buttonY
        case .lb: pad.leftShoulder
        case .rb: pad.rightShoulder
        case .lt: pad.leftTrigger
        case .rt: pad.rightTrigger
        case .l3: pad.leftThumbstickButton
        case .r3: pad.rightThumbstickButton
        case .menu: pad.buttonMenu
        case .options: pad.buttonOptions
        case .home: pad.buttonHome
        case .dpadUp: pad.dpad.up
        case .dpadDown: pad.dpad.down
        case .dpadLeft: pad.dpad.left
        case .dpadRight: pad.dpad.right
        }
    }

    func isPressed(_ pad: GCExtendedGamepad) -> Bool { element(pad)?.isPressed == true }
}

/// The mapping as saved: a control left out is at its default; one cleared has no key / button.
struct Bindings {
    private(set) var keys: [Control: UInt16] = [:]
    private(set) var pads: [Control: PadButton] = [:]

    /// The library's own defaults; the player reads them from there.
    static var store: UserDefaults {
        Bundle.main.bundleIdentifier == "app.bloom.Bloom" ? .standard : UserDefaults(suiteName: "app.bloom.Bloom") ?? .standard
    }
    private static let keysKey = "keyBindings", padsKey = "padBindings"

    static func load() -> Bindings {
        var b = Bindings()
        let savedKeys = store.dictionary(forKey: keysKey) as? [String: Int] ?? [:]
        let savedPads = store.dictionary(forKey: padsKey) as? [String: String] ?? [:]
        for c in Control.allCases {
            if let k = savedKeys[c.rawValue] {
                if k >= 0 { b.keys[c] = UInt16(k) }
            } else if let k = c.defaultKey {
                b.keys[c] = k
            }
            if let p = savedPads[c.rawValue] {
                if let button = PadButton(rawValue: p) { b.pads[c] = button }
            } else if let p = c.defaultPad {
                b.pads[c] = p
            }
        }
        return b
    }

    func save() {
        var k: [String: Int] = [:], p: [String: String] = [:]
        for c in Control.allCases {
            if keys[c] != c.defaultKey { k[c.rawValue] = keys[c].map(Int.init) ?? -1 }
            if pads[c] != c.defaultPad { p[c.rawValue] = pads[c]?.rawValue ?? "" }
        }
        Self.store.set(k, forKey: Self.keysKey)
        Self.store.set(p, forKey: Self.padsKey)
    }

    static func reset() {
        store.removeObject(forKey: keysKey)
        store.removeObject(forKey: padsKey)
    }

    /// A key does one thing in a group of controls that work at the same time: setting it takes it off the others.
    mutating func setKey(_ key: UInt16?, for control: Control) {
        if let key {
            for c in Control.allCases where c != control && keys[c] == key && Self.clash(c, control) { keys[c] = nil }
        }
        keys[control] = key
    }

    mutating func setPad(_ button: PadButton?, for control: Control) {
        if let button {
            for c in Control.allCases where c != control && pads[c] == button && Self.clash(c, control) { pads[c] = nil }
        }
        pads[control] = button
    }

    /// Two controls clash when one game uses both: the 3DS's own buttons never meet the DS hotkeys or the companion.
    private static func clash(_ p: Control, _ q: Control) -> Bool {
        let threeDs: Set<Control> = [.dsUp, .dsDown, .dsLeft, .dsRight, .zl, .zr, .home]
        let notThreeDs: Set<Control> = [.companion, .touchScreen, .dsLayout]
        return !(threeDs.contains(p) && notThreeDs.contains(q)) && !(threeDs.contains(q) && notThreeDs.contains(p))
    }

    func key(_ c: Control) -> UInt16? { keys[c] }
    func pad(_ c: Control) -> PadButton? { pads[c] }

    /// The controls a held set of keys works.
    func controls(forKeys held: Set<UInt16>) -> Set<Control> {
        Set(Control.allCases.filter { c in keys[c].map(held.contains) == true })
    }

    func pressed(_ c: Control, _ pad: GCExtendedGamepad?) -> Bool {
        guard let pad, let button = pads[c] else { return false }
        return button.isPressed(pad)
    }
}

/// A key's name for Settings, from its key code (a US layout's).
enum KeyName {
    static func of(_ code: UInt16) -> String {
        if let special = specials[code] { return special }
        if let ch = letters[code] { return ch }
        return "Key \(code)"
    }

    private static let specials: [UInt16: String] = [
        126: "↑", 125: "↓", 123: "←", 124: "→", 36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape",
        117: "⌦", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 76: "Enter",
        56: "Left Shift", 60: "Right Shift", 59: "Left Control", 62: "Right Control", 58: "Left Option",
        61: "Right Option", 57: "Caps Lock",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5",
        88: "Keypad 6", 89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
    ]

    private static let letters: [UInt16: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L", 46: "M",
        45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
    ]

    /// The modifier keys a binding can be: each flagsChanged for one is a press or a release (never keyDown).
    static let modifiers: Set<UInt16> = [56, 60, 59, 62, 58, 61]
}
