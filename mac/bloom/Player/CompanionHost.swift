import AppKit
import SwiftUI

/// The game's window on one screen, PokeDaisy's single-screen handheld (docs/manual/devices.md): the game, and the
/// companion over it. COMPANION VIEW picks how: WINDOW (the default) opens it in the middle over the dimmed game, with
/// the buttons (beside the game instead when the window has room for both); SIDE PANEL slides it in on the right, where
/// its padlock locks it beside the game, the buttons staying with the game.
@MainActor
final class CompanionHost: NSView {
    let game: GameView
    let model: CompanionModel
    private let hosting: NSHostingView<CompanionView>
    private let dim = DimView()
    private let openTab = NSButton()
    private(set) var isOpen = false

    static let panelWidth: CGFloat = 380
    private static var prefs: UserDefaults { GameView.prefs }
    private var panel: Bool { Self.prefs.string(forKey: "companionView") == "panel" }
    private var locked: Bool { panel && Self.prefs.bool(forKey: "companionPanelLocked") }

    /// The window's content width with the locked panel beside the game, for a window opened at [gameWidth].
    static func startWidth(_ gameWidth: CGFloat) -> CGFloat {
        prefs.string(forKey: "companionView") == "panel" && prefs.bool(forKey: "companionPanelLocked")
            ? gameWidth + panelWidth : gameWidth
    }

    init(frame: CGRect, game: GameView, model: CompanionModel) {
        self.game = game
        self.model = model
        hosting = NSHostingView(rootView: CompanionView(model: model))
        super.init(frame: frame)
        addSubview(game)

        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        dim.onClick = { [weak self] in self?.setOpen(false) }
        dim.isHidden = true
        addSubview(dim)

        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 12
        hosting.layer?.masksToBounds = true
        hosting.isHidden = true
        addSubview(hosting)

        openTab.bezelStyle = .smallSquare
        openTab.isBordered = false
        openTab.wantsLayer = true
        openTab.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        openTab.layer?.cornerRadius = 6
        openTab.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Companion")
        openTab.contentTintColor = .white
        openTab.toolTip = "Companion (C)"
        openTab.target = self
        openTab.action = #selector(tabClicked)
        addSubview(openTab)

        model.close = { [weak self] in self?.setOpen(false) }
        model.toggleLock = { [weak self] in self?.toggleLock() }
        game.companionToggle = { [weak self] in self?.toggle() }
        game.companionPress = { [weak model] in model?.press($0) }
        syncModel()
        if locked { setOpen(true) }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func tabClicked() { toggle() }

    func toggle() { setOpen(!isOpen) }

    func setOpen(_ open: Bool) {
        // A locked panel stays: only its padlock lets it go.
        if !open, locked { return }
        isOpen = open
        if open, model.picked == nil { model.cursor = 0 }
        game.companionHasButtons = open && !panel
        game.releaseKeys()
        syncModel()
        needsLayout = true
        window?.makeFirstResponder(game)
    }

    private func toggleLock() {
        let nowLocked = !locked
        Self.prefs.set(nowLocked, forKey: "companionPanelLocked")
        syncModel()
        widen(by: nowLocked ? Self.panelWidth : -Self.panelWidth)
        needsLayout = true
    }

    private func syncModel() {
        model.isPanel = panel
        model.panelLocked = locked
    }

    /// The window grows by the panel's width as it locks (and shrinks back), so the game keeps its size.
    private func widen(by dx: CGFloat) {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { return }
        let content = w.contentRect(forFrameRect: w.frame)
        w.contentAspectRatio = NSSize(width: content.width + dx, height: content.height)
        var f = w.frame
        f.size.width += dx
        w.setFrame(f, display: true, animate: true)
    }

    override func layout() {
        super.layout()
        let b = bounds
        let pw = min(Self.panelWidth, b.width * 0.6)
        if panel && locked {
            game.frame = CGRect(x: 0, y: 0, width: b.width - pw, height: b.height)
        } else {
            game.frame = b
        }
        // A window wide enough for the game and the companion side by side (full screen on a wide display): WINDOW
        // opens it as a third pane beside the picture, the game moved over rather than covered.
        let room = b.width - b.height * game.pictureAspect
        if panel {
            hosting.frame = CGRect(x: b.width - pw, y: 0, width: pw, height: b.height)
            hosting.layer?.cornerRadius = 0
            dim.isHidden = true
        } else if isOpen, room >= Self.panelWidth * 0.8 {
            let paneWidth = min(room, Self.panelWidth * 1.25)
            game.frame = CGRect(x: 0, y: 0, width: b.width - paneWidth, height: b.height)
            hosting.frame = CGRect(x: b.width - paneWidth, y: 0, width: paneWidth, height: b.height)
            hosting.layer?.cornerRadius = 0
            dim.isHidden = true
        } else {
            let w = min(b.width * 0.88, 560), h = b.height * 0.88
            hosting.frame = CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
            hosting.layer?.cornerRadius = 12
            dim.frame = b
            dim.isHidden = !isOpen
        }
        hosting.isHidden = !isOpen
        openTab.isHidden = isOpen
        // Halfway down the right edge, where a DS game's PICTURE IN PICTURE corner leaves it free.
        openTab.frame = CGRect(x: b.width - 34, y: (b.height - 40) / 2, width: 28, height: 40)
    }
}

/// The dim round the companion's window: a click there closes it.
private final class DimView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}
