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

    // Settings::NativeButton bits.
    private enum B {
        static let a: UInt32 = 1 << 0, b: UInt32 = 1 << 1, x: UInt32 = 1 << 2, y: UInt32 = 1 << 3
        static let up: UInt32 = 1 << 4, down: UInt32 = 1 << 5, left: UInt32 = 1 << 6, right: UInt32 = 1 << 7
        static let l: UInt32 = 1 << 8, r: UInt32 = 1 << 9, start: UInt32 = 1 << 10, select: UInt32 = 1 << 11
        static let zl: UInt32 = 1 << 14, zr: UInt32 = 1 << 15, home: UInt32 = 1 << 16
    }

    private static let keyMap: [UInt16: UInt32] = [
        34: B.up, 40: B.down, 38: B.left, 37: B.right,  // I K J L: the D-pad
        6: B.a, 7: B.b, 48: B.x, 3: B.y,               // Z X Tab F
        12: B.l, 14: B.r, 18: B.zl, 19: B.zr,          // Q E 1 2
        36: B.start, 51: B.select, 4: B.home,          // Return Delete H
    ]
    private static let fastForwardKey: UInt16 = 49     // Space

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
        if event.keyCode == Self.fastForwardKey { session.setFastForward(true) }
    }

    override func keyUp(with event: NSEvent) {
        held.remove(event.keyCode)
        if event.keyCode == Self.fastForwardKey { session.setFastForward(false) }
    }

    override func flagsChanged(with event: NSEvent) {}

    private func poll() {
        var bits = held.reduce(0) { $0 | (Self.keyMap[$1] ?? 0) }
        // The arrow keys are the circle pad, as the 3DS games walk with it.
        var x: Float = 0, y: Float = 0
        if held.contains(123) { x -= 1 }
        if held.contains(124) { x += 1 }
        if held.contains(126) { y += 1 }
        if held.contains(125) { y -= 1 }
        if let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad {
            if pad.dpad.up.isPressed { bits |= B.up }
            if pad.dpad.down.isPressed { bits |= B.down }
            if pad.dpad.left.isPressed { bits |= B.left }
            if pad.dpad.right.isPressed { bits |= B.right }
            // The game's A is the pad's right face button, as on the consoles.
            if pad.buttonB.isPressed { bits |= B.a }
            if pad.buttonA.isPressed { bits |= B.b }
            if pad.buttonY.isPressed { bits |= B.x }
            if pad.buttonX.isPressed { bits |= B.y }
            if pad.leftShoulder.isPressed { bits |= B.l }
            if pad.rightShoulder.isPressed { bits |= B.r }
            if pad.leftTrigger.isPressed { bits |= B.zl }
            if pad.rightTrigger.isPressed { bits |= B.zr }
            if pad.buttonMenu.isPressed { bits |= B.start }
            if pad.buttonOptions?.isPressed == true { bits |= B.select }
            if pad.buttonHome?.isPressed == true { bits |= B.home }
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
