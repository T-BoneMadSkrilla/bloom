import AppKit
import GameController
import QuartzCore

/// A 3DS game's window: a CAMetalLayer Azahar draws both screens into (the 3DS's own stacking, fitted to the window),
/// the keyboard and controller as the buttons and circle pad, the mouse as the stylus.
final class N3dsView: NSView {
    private let session: N3dsSession
    private var held = Set<UInt16>()
    private var timer: Timer?
    private var started = false
    private var touching = false
    private var fastForwarding = false

    // Settings::NativeButton bits.
    private enum B {
        static let a: UInt32 = 1 << 0, b: UInt32 = 1 << 1, x: UInt32 = 1 << 2, y: UInt32 = 1 << 3
        static let up: UInt32 = 1 << 4, down: UInt32 = 1 << 5, left: UInt32 = 1 << 6, right: UInt32 = 1 << 7
        static let l: UInt32 = 1 << 8, r: UInt32 = 1 << 9, start: UInt32 = 1 << 10, select: UInt32 = 1 << 11
        static let zl: UInt32 = 1 << 14, zr: UInt32 = 1 << 15, home: UInt32 = 1 << 16
    }

    /// BUTTON MAPPING (Bindings.swift): Up / Down / Left / Right's keys are the circle pad, the D-pad rows the 3DS's own.
    private var bindings = Bindings.load()
    private var keyObserver: NSObjectProtocol?
    private static let buttonBits: [Control: UInt32] = [
        .dsUp: B.up, .dsDown: B.down, .dsLeft: B.left, .dsRight: B.right, .a: B.a, .b: B.b, .x: B.x, .y: B.y,
        .l: B.l, .r: B.r, .zl: B.zl, .zr: B.zr, .start: B.start, .select: B.select, .home: B.home,
    ]

    init(frame: CGRect, session: N3dsSession) {
        self.session = session
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.backgroundColor = NSColor.black.cgColor
        return layer
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = window.map { w in
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.bindings = Bindings.load() }
            }
        }
        guard window != nil, timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        handLayer()
    }

    override func layout() {
        super.layout()
        handLayer()
    }

    /// The layer and its size in pixels to Azahar; the game starts once it has one.
    private func handLayer() {
        guard let layer = layer as? CAMetalLayer, let window else { return }
        let scale = window.backingScaleFactor
        layer.contentsScale = scale
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard w > 0, h > 0 else { return }
        pkn3_set_layer(Unmanaged.passUnretained(layer).toOpaque(), Int32(w), Int32(h))
        if !started {
            started = true
            session.run()
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: input

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { return super.keyDown(with: event) }
        if event.isARepeat { return }
        held.insert(event.keyCode)
    }

    override func keyUp(with event: NSEvent) {
        held.remove(event.keyCode)
    }

    /// Shift, Control and Option can be buttons too: each change of one is its press or its release.
    override func flagsChanged(with event: NSEvent) {
        guard KeyName.modifiers.contains(event.keyCode) else { return }
        if held.contains(event.keyCode) { held.remove(event.keyCode) } else { held.insert(event.keyCode) }
    }

    private func poll() {
        let keys = bindings.controls(forKeys: held)
        var bits = keys.reduce(0) { $0 | (Self.buttonBits[$1] ?? 0) }
        var x: Float = 0, y: Float = 0
        if keys.contains(.left) { x -= 1 }
        if keys.contains(.right) { x += 1 }
        if keys.contains(.up) { y += 1 }
        if keys.contains(.down) { y -= 1 }
        let ff = keys.contains(.fastForward) || bindings.pressed(.fastForward, Pad.current)
        if ff != fastForwarding {
            fastForwarding = ff
            session.setFastForward(ff)
        }
        if let pad = Pad.current {
            for (control, bit) in Self.buttonBits where bindings.pressed(control, pad) { bits |= bit }
            // A controller's circle pad is its left stick.
            let sx = pad.leftThumbstick.xAxis.value, sy = pad.leftThumbstick.yAxis.value
            if abs(sx) > abs(x) { x = sx }
            if abs(sy) > abs(y) { y = sy }
        }
        pkn3_set_buttons(bits)
        pkn3_set_stick(x, y)
    }

    // MARK: the stylus

    override func mouseDown(with event: NSEvent) { touch(event, action: 0) }
    override func mouseDragged(with event: NSEvent) { touch(event, action: 1) }
    override func mouseUp(with event: NSEvent) { touch(event, action: 2) }

    private func touch(_ event: NSEvent, action: Int32) {
        let p = convert(event.locationInWindow, from: nil)
        let scale = window?.backingScaleFactor ?? 2
        let x = Int32(p.x * scale), y = Int32((bounds.height - p.y) * scale)
        if action == 0 { touching = true }
        guard touching else { return }
        if action == 2 { touching = false }
        pkn3_touch(x, y, action)
    }
}
