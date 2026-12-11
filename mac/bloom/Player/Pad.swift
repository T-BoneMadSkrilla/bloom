import GameController

/// The game controller both game views read. Bloom starts the player as a plain process, which macOS's controller
/// service may not count as the frontmost app, so input is taken in the background too; the player is the game.
enum Pad {
    private(set) static var current: GCExtendedGamepad?

    static func setUp() {
        GCController.shouldMonitorBackgroundEvents = true
        let center = NotificationCenter.default
        center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { note in
            guard let c = note.object as? GCController else { return }
            print("bloom: controller connected: \(c.vendorName ?? "unknown")")
            claim(c)
        }
        center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { note in
            guard let c = note.object as? GCController else { return }
            print("bloom: controller disconnected: \(c.vendorName ?? "unknown")")
            if current === c.extendedGamepad { current = GCController.controllers().first?.extendedGamepad }
        }
        center.addObserver(forName: .GCControllerDidBecomeCurrent, object: nil, queue: .main) { note in
            if let pad = (note.object as? GCController)?.extendedGamepad { current = pad }
        }
        GCController.controllers().forEach(claim)
    }

    /// The Home, Menu and View buttons are the game's, not a shortcut to Launchpad or the system's overlay.
    private static func claim(_ c: GCController) {
        guard let pad = c.extendedGamepad else { return }
        for b in [pad.buttonHome, pad.buttonMenu, pad.buttonOptions] { b?.preferredSystemGestureState = .disabled }
        current = pad
    }

    /// Fast-forward while the right stick is pressed in.
    static var fastForward: Bool { current?.rightThumbstickButton?.isPressed == true }
}
