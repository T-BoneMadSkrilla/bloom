import AppKit
import GameController
import MetalKit

/// The companion's own buttons, while its window has them (CompanionModel.press).
enum CompanionButton {
    case up, down, left, right, a, b, l, r, start
}

/// The game's picture in Metal: the last frame as a texture, fitted to the window at its own shape, sharp pixels. A DS
/// game is laid out by DS LAYOUT (DsLayout.h). It also takes the keyboard, the controller and the mouse as the stylus.
final class GameView: MTKView, MTKViewDelegate {
    private let emulator: Emulator
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    private var fieldTexture: MTLTexture?
    private var stripTexture: MTLTexture?
    private var serial = -1, fieldSerial = -1, stripSerial = -1
    private var keyboard: UInt32 = 0
    private var held = Set<UInt16>()
    private var fastForwarding = false

    // DS LAYOUT
    private var dsMode: Int32
    private var manualTouch = false
    private var layout = PkdsArrangement()
    private var stage = CGRect.zero           // the 512x384 stage, in view points (bottom-left origin)
    private var penDown = false
    private let notice = NSTextField(labelWithString: "")
    private var padWas = Set<String>()

    /// The companion's window has the buttons: set by the window, which takes them through [companionPress].
    var companionHasButtons = false
    var companionPress: ((CompanionButton) -> Void)?
    var companionToggle: (() -> Void)?
    private var repeatAt: [CompanionButton: CFTimeInterval] = [:]

    /// Bloom's own mode: the top screen fills this window, the touch screen gets one of its own (TouchWindow).
    static let twoWindows: Int32 = 7
    static let dsModes: [(Int32, String)] = [
        (Int32(PKDS_ONE), "ONE SCREEN"), (Int32(PKDS_SIDE), "SIDE BY SIDE"), (Int32(PKDS_LARGE_SMALL), "LARGE + SMALL"),
        (Int32(PKDS_PIP), "PICTURE IN PICTURE"), (Int32(PKDS_STACKED), "STACKED"), (twoWindows, "TWO WINDOWS"),
    ]
    static let prefs = UserDefaults(suiteName: "app.bloom.Bloom") ?? .standard
    /// Settings' DS LAYOUT is where every game starts; G / RT keeps a game's own pick under this key.
    private var gameLayoutKey: String { "dsLayout." + emulator.rom.deletingPathExtension().lastPathComponent }
    private var touchWindow: TouchWindow?

    // The split between two screens, dragged at the gap between them: the top screen's share of the stage's width
    // (SIDE BY SIDE, LARGE + SMALL) or height (STACKED), per mode.
    private static let splitRange: [Int32: ClosedRange<CGFloat>] = [
        Int32(PKDS_SIDE): 0.25...0.75, Int32(PKDS_LARGE_SMALL): 0.55...0.85, Int32(PKDS_STACKED): 0.25...0.75,
    ]
    private var splitDragging = false

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 pos [[position]]; float2 uv; };
    struct U { float4 part; float4 color; int mode; };
    vertex V vmain(uint vid [[vertex_id]], constant U &u [[buffer(0)]]) {
        float2 p[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        float2 t[4] = { float2(0, 1), float2(1, 1), float2(0, 0), float2(1, 0) };
        V o;
        o.pos = float4(p[vid], 0, 1);
        o.uv = u.part.xy + t[vid] * u.part.zw;
        return o;
    }
    fragment float4 fmain(V in [[stage_in]], texture2d<float> tex [[texture(0)]], constant U &u [[buffer(0)]]) {
        if (u.mode == 2) return u.color;
        if (u.mode == 1) {
            // The spare room: a 3x3 box two DS pixels apart, darkened to two thirds (layout.cpp's ds_compose).
            constexpr sampler l(filter::linear, address::clamp_to_edge);
            float2 step = 2.0 / float2(tex.get_width(), tex.get_height());
            float3 sum = 0;
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++)
                sum += tex.sample(l, clamp(in.uv + float2(x, y) * step, u.part.xy, u.part.xy + u.part.zw)).rgb;
            return float4(sum / 9 * (2.0 / 3.0), 1);
        }
        constexpr sampler s(filter::nearest, address::clamp_to_edge);
        return float4(tex.sample(s, in.uv).rgb, 1);
    }
    """

    struct Uniforms {
        var part: SIMD4<Float>
        var color: SIMD4<Float> = .zero
        var mode: Int32 = 0
    }

    init(frame: CGRect, emulator: Emulator) {
        self.emulator = emulator
        let own = Self.prefs.object(forKey: "dsLayout." + emulator.rom.deletingPathExtension().lastPathComponent) as? Int
        let saved = own ?? Self.prefs.object(forKey: "dsLayout") as? Int
        dsMode = Self.dsModes.first { Int($0.0) == saved }?.0 ?? Int32(PKDS_ONE)
        let device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        let library = try! device.makeLibrary(source: Self.shader, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "vmain")
        desc.fragmentFunction = library.makeFunction(name: "fmain")
        let color = desc.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        pipeline = try! device.makeRenderPipelineState(descriptor: desc)
        super.init(frame: frame, device: device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        preferredFramesPerSecond = 60
        delegate = self
        emulator.setDsLayout(Self.engineMode(dsMode), manualTouch: false)

        notice.font = .systemFont(ofSize: 15, weight: .bold)
        notice.textColor = .white
        notice.alignment = .center
        notice.wantsLayer = true
        notice.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        notice.layer?.cornerRadius = 8
        notice.alphaValue = 0
        addSubview(notice)
    }

    required init(coder: NSCoder) { fatalError("not from a nib") }

    // MARK: drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        pollController()
        emulator.setKeys(companionHasButtons ? 0 : keyboard | controllerKeys())
        serial = emulator.takeFrame(after: serial) { pixels, w, h in
            texture = upload(pixels, w, h, into: texture)
        }
        if emulator.platform == .nds {
            let taken: PkdsArrangement
            (taken, fieldSerial, stripSerial) = emulator.takeDsLayout(fieldAfter: fieldSerial, stripAfter: stripSerial) {
                fieldTexture = upload($0, 256, 192, into: fieldTexture)
            } _: {
                stripTexture = upload($0, 512, 384, into: stripTexture)
            }
            layout = split(taken)
        }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        if let texture {
            if emulator.platform == .nds {
                drawDs(encoder, texture)
            } else {
                let size = drawableSize
                let scale = min(size.width / CGFloat(texture.width), size.height / CGFloat(texture.height))
                let w = CGFloat(texture.width) * scale, h = CGFloat(texture.height) * scale
                quad(encoder, CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h), texture,
                     part: SIMD4(0, 0, 1, 1))
            }
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    private func upload(_ pixels: UnsafeBufferPointer<UInt32>, _ w: Int, _ h: Int, into old: MTLTexture?) -> MTLTexture? {
        var tex = old
        if tex?.width != w || tex?.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            tex = device!.makeTexture(descriptor: d)
        }
        tex?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels.baseAddress!, bytesPerRow: w * 4)
        return tex
    }

    /// [r] in drawable pixels, top-left origin.
    private func quad(_ e: MTLRenderCommandEncoder, _ r: CGRect, _ tex: MTLTexture?, part: SIMD4<Float>, mode: Int32 = 0,
                      color: SIMD4<Float> = .zero) {
        let size = drawableSize
        let clipped = r.intersection(CGRect(origin: .zero, size: size))
        guard clipped.width > 0, clipped.height > 0 else { return }
        // A viewport can't reach past the drawable: crop the texture's part with it.
        var p = part
        p.x += Float((clipped.minX - r.minX) / r.width) * part.z
        p.y += Float((clipped.minY - r.minY) / r.height) * part.w
        p.z *= Float(clipped.width / r.width)
        p.w *= Float(clipped.height / r.height)
        e.setViewport(MTLViewport(originX: Double(clipped.minX), originY: Double(clipped.minY),
                                  width: Double(clipped.width), height: Double(clipped.height), znear: 0, zfar: 1))
        var u = Uniforms(part: p, color: color, mode: mode)
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        if let tex { e.setFragmentTexture(tex, index: 0) }
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private static let topPart = SIMD4<Float>(0, 0, 1, 0.5), touchPart = SIMD4<Float>(0, 0.5, 1, 0.5)

    /// layout.cpp's ds_compose, drawn by the GPU: the stage fitted to the window, the room round it filled with the game
    /// blurred, never black bars.
    private func drawDs(_ e: MTLRenderCommandEncoder, _ tex: MTLTexture) {
        let size = drawableSize
        let s = min(size.width / 512, size.height / 384)
        let origin = CGPoint(x: ((size.width - 512 * s) / 2).rounded(), y: ((size.height - 384 * s) / 2).rounded())
        let ratio = bounds.width / max(size.width, 1)
        stage = CGRect(x: origin.x * ratio, y: (size.height - origin.y - 384 * s) * ratio, width: 512 * s * ratio,
                       height: 384 * s * ratio)
        func px(_ r: PkdsRect) -> CGRect {
            CGRect(x: origin.x + CGFloat(r.x) * s, y: origin.y + CGFloat(r.y) * s, width: CGFloat(r.w) * s,
                   height: CGFloat(r.h) * s)
        }
        let a = layout
        let field = a.useField ? fieldTexture : nil
        let whole = PkdsRect(x: 0, y: 0, w: 512, h: 384)

        // The backdrop: the held field, else the top screen (the touch screen when it's the only one), covering the
        // window and cropped at its middle.
        let (bgTex, bgPart): (MTLTexture, SIMD4<Float>) = field.map { ($0, SIMD4(0, 0, 1, 1)) }
            ?? (a.top.w <= 0 && a.touch.w > 0 ? (tex, Self.touchPart) : (tex, Self.topPart))
        let fullTop = a.top.x == 0 && a.top.y == 0 && a.top.w == 512 && a.top.h == 384
        let cover = max(size.width / 256, size.height / 192)
        let cw = Float(min(1, size.width / cover / 256)), ch = Float(min(1, size.height / cover / 192))
        var coverPart = bgPart
        coverPart.x += bgPart.z * (1 - cw) / 2
        coverPart.y += bgPart.w * (1 - ch) / 2
        coverPart.z *= cw
        coverPart.w *= ch
        let stageFills = abs(size.width - 512 * s) < 2 && abs(size.height - 384 * s) < 2
        if !(stageFills && (fullTop || field != nil)) {
            quad(e, CGRect(origin: .zero, size: size), bgTex, part: coverPart, mode: 1)
        }
        if let field { quad(e, px(whole), field, part: SIMD4(0, 0, 1, 1)) }

        func dim(_ alpha: Float) {
            quad(e, CGRect(origin: .zero, size: size), nil, part: .zero, mode: 2, color: SIMD4(0, 0, 0, alpha))
        }
        func frame(_ r: PkdsRect) {
            let f = px(r)
            quad(e, f.insetBy(dx: -5 * s, dy: -5 * s), nil, part: .zero, mode: 2,
                 color: SIMD4(0x30 / 255, 0x38 / 255, 0x40 / 255, 1))
            quad(e, f.insetBy(dx: -3 * s, dy: -3 * s), nil, part: .zero, mode: 2, color: SIMD4(0.97, 0.97, 0.97, 1))
        }
        if a.floating {
            if field == nil, a.top.w > 0 { quad(e, px(a.top), tex, part: Self.topPart) }
            dim(130 / 255)
            frame(a.touch)
            quad(e, px(a.touch), tex, part: Self.touchPart)
            return
        }
        let waiting = field != nil && a.top.w <= 0 && a.touch.w <= 0 && !a.modal
        if waiting { dim(110 / 255) }
        if a.modal {
            dim(110 / 255)
            frame(PkdsRect(x: a.top.x, y: a.top.y, w: a.top.w + a.touch.w, h: a.top.h))
        }
        if a.strip, let stripTexture {
            quad(e, px(a.top), stripTexture, part: SIMD4(0, 0, 1, 1))
        } else if a.top.w > 0 {
            quad(e, px(a.top), tex, part: Self.topPart)
        }
        if a.touch.w > 0 {
            if a.top.w == 512 { frame(a.touch) }
            quad(e, px(a.touch), tex, part: Self.touchPart)
        }
    }

    /// The game's picture's width over its height: a DS game's stage, else the frame's own.
    var pictureAspect: CGFloat {
        if emulator.platform == .nds { return 4 / 3 }
        let (w, h) = emulator.frameSize
        return w > 0 && h > 0 ? CGFloat(w) / CGFloat(h) : 3 / 2
    }

    // MARK: DS LAYOUT and TOUCH SCREEN

    /// TWO WINDOWS is the engine's TOP: the top screen alone in this window.
    private static func engineMode(_ mode: Int32) -> Int32 { mode == twoWindows ? 1 : mode }

    private func stepDsLayout() {
        let i = Self.dsModes.firstIndex { $0.0 == dsMode } ?? 0
        let next = Self.dsModes[(i + 1) % Self.dsModes.count]
        dsMode = next.0
        manualTouch = false
        Self.prefs.set(Int(dsMode), forKey: gameLayoutKey)
        emulator.setDsLayout(Self.engineMode(dsMode), manualTouch: false)
        syncTouchWindow()
        show(next.1)
    }

    private func toggleTouchScreen() {
        if dsMode == Self.twoWindows {
            touchWindow?.orderFrontRegardless()
            return
        }
        guard dsMode == Int32(PKDS_ONE) || dsMode == Int32(PKDS_PIP) else { return }
        manualTouch.toggle()
        emulator.setDsLayout(dsMode, manualTouch: manualTouch)
    }

    private func syncTouchWindow() {
        guard emulator.platform == .nds, window != nil else { return }
        if dsMode == Self.twoWindows {
            if touchWindow == nil { touchWindow = TouchWindow(emulator: emulator) }
            touchWindow?.orderFront(nil)
        } else {
            touchWindow?.orderOut(nil)
            touchWindow = nil
        }
    }

    /// The share the player dragged the split to, else the layout's own.
    private func splitShare(_ mode: Int32) -> CGFloat? {
        guard let range = Self.splitRange[mode], let v = Self.prefs.object(forKey: "dsSplit.\(mode)") as? Double else {
            return nil
        }
        return min(max(CGFloat(v), range.lowerBound), range.upperBound)
    }

    /// Two screens beside each other or stacked, at the dragged split: the top screen's share of the stage, both at
    /// the DS's shape. A page the game opens over the field (modal) or the floating touch screen keep their own place.
    private func split(_ a: PkdsArrangement) -> PkdsArrangement {
        guard !a.floating, !a.modal, a.top.w > 0, a.touch.w > 0, let f = splitShare(dsMode) else { return a }
        var out = a
        if dsMode == Int32(PKDS_STACKED) {
            let th = Int32((384 * f).rounded()), bh = 384 - th
            let tw = th * 4 / 3, bw = bh * 4 / 3
            out.top = PkdsRect(x: (512 - tw) / 2, y: 0, w: tw, h: th)
            out.touch = PkdsRect(x: (512 - bw) / 2, y: th, w: bw, h: bh)
        } else {
            let tw = Int32((512 * f).rounded()), bw = 512 - tw
            let th = tw * 3 / 4, bh = bw * 3 / 4
            let ty = (384 - th) / 2
            out.top = PkdsRect(x: 0, y: ty, w: tw, h: th)
            // LARGE + SMALL keeps the small screen level with the large one's bottom, SIDE BY SIDE centres both.
            let by = dsMode == Int32(PKDS_LARGE_SMALL) ? ty + th - bh : (384 - bh) / 2
            out.touch = PkdsRect(x: tw, y: by, w: bw, h: bh)
        }
        return out
    }

    /// The gap between two screens, where the split is dragged (in stage pixels, with some room either side).
    private func onSplit(_ p: CGPoint) -> Bool {
        let a = layout
        guard Self.splitRange[dsMode] != nil, !a.floating, !a.modal, a.top.w > 0, a.touch.w > 0 else { return false }
        if dsMode == Int32(PKDS_STACKED) {
            let y = CGFloat(a.top.y + a.top.h)
            return abs(p.y - y) < 10 && p.x >= CGFloat(min(a.top.x, a.touch.x)) &&
                p.x <= CGFloat(max(a.top.x + a.top.w, a.touch.x + a.touch.w))
        }
        let x = CGFloat(a.top.x + a.top.w)
        return abs(p.x - x) < 10 && p.y >= CGFloat(min(a.top.y, a.touch.y)) &&
            p.y <= CGFloat(max(a.top.y + a.top.h, a.touch.y + a.touch.h))
    }

    private func dragSplit(to p: CGPoint) {
        guard let range = Self.splitRange[dsMode] else { return }
        let f = dsMode == Int32(PKDS_STACKED) ? p.y / 384 : p.x / 512
        Self.prefs.set(Double(min(max(f, range.lowerBound), range.upperBound)), forKey: "dsSplit.\(dsMode)")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        guard emulator.platform == .nds else { return }
        if onSplit(stagePoint(event)) {
            (dsMode == Int32(PKDS_STACKED) ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func show(_ text: String) {
        notice.stringValue = "  \(text)  "
        notice.sizeToFit()
        notice.frame.size.width += 16
        notice.frame.size.height += 8
        notice.frame.origin = CGPoint(x: (bounds.width - notice.frame.width) / 2, y: bounds.height - notice.frame.height - 16)
        notice.alphaValue = 1
        let shown = notice.stringValue
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.notice.stringValue == shown else { return }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; self.notice.animator().alphaValue = 0 }
        }
    }

    // MARK: keyboard

    override var acceptsFirstResponder: Bool { true }

    /// BUTTON MAPPING (Bindings.swift), read again each time the game's window comes forward.
    private var bindings = Bindings.load()
    private var keyObserver: NSObjectProtocol?

    private static let gameBits: [Control: UInt32] = [
        .up: Key.up, .down: Key.down, .left: Key.left, .right: Key.right, .a: Key.a, .b: Key.b, .x: Key.x, .y: Key.y,
        .l: Key.l, .r: Key.r, .start: Key.start, .select: Key.select,
    ]
    private static let companionButtons: [Control: CompanionButton] = [
        .up: .up, .down: .down, .left: .left, .right: .right, .a: .a, .b: .b, .l: .l, .r: .r, .start: .start,
    ]
    private static let escape: UInt16 = 53

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { return super.keyDown(with: event) }
        press(event.keyCode, repeated: event.isARepeat)
    }

    override func keyUp(with event: NSEvent) {
        held.remove(event.keyCode)
        updateKeys()
    }

    /// Shift, Control and Option can be buttons too: each change of one is its press or its release.
    override func flagsChanged(with event: NSEvent) {
        guard KeyName.modifiers.contains(event.keyCode) else { return }
        if held.contains(event.keyCode) {
            held.remove(event.keyCode)
            updateKeys()
        } else {
            press(event.keyCode, repeated: false)
        }
    }

    private func press(_ code: UInt16, repeated: Bool) {
        let controls = bindings.controls(forKeys: [code])
        if controls.contains(.companion), !repeated { companionToggle?(); return }
        if companionHasButtons {
            if code == Self.escape {
                companionPress?(.b)
            } else if let b = controls.lazy.compactMap({ Self.companionButtons[$0] }).first {
                companionPress?(b)
            }
            return
        }
        if repeated { return }
        if emulator.platform == .nds {
            if controls.contains(.touchScreen) { return toggleTouchScreen() }
            if controls.contains(.dsLayout) { return stepDsLayout() }
        }
        held.insert(code)
        updateKeys()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncTouchWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = window.map { w in
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.bindings = Bindings.load() }
            }
        }
    }

    /// Opening the companion's window lets go of every key, so none stays held in the game.
    func releaseKeys() {
        held.removeAll()
        updateKeys()
    }

    private func updateKeys() {
        keyboard = bindings.controls(forKeys: held).reduce(0) { $0 | (Self.gameBits[$1] ?? 0) }
    }

    // MARK: controller

    private func controllerKeys() -> UInt32 {
        guard let pad = Pad.current else { return 0 }
        var bits: UInt32 = 0
        for (control, bit) in Self.gameBits where bindings.pressed(control, pad) { bits |= bit }
        // The left stick walks whatever the D-pad's buttons are.
        let stick = pad.leftThumbstick
        if stick.yAxis.value > 0.5 { bits |= Key.up }
        if stick.yAxis.value < -0.5 { bits |= Key.down }
        if stick.xAxis.value < -0.5 { bits |= Key.left }
        if stick.xAxis.value > 0.5 { bits |= Key.right }
        // Outside a DS game the DS hotkeys' buttons (the triggers, unless moved) are L and R.
        if emulator.platform != .nds {
            if bindings.pressed(.touchScreen, pad) { bits |= Key.l }
            if bindings.pressed(.dsLayout, pad) { bits |= Key.r }
        }
        return bits
    }

    /// The controller's hotkeys and, while the companion's window is open, its buttons for the companion: pressed once
    /// on the way down, repeated while a direction is held.
    private func pollController() {
        let ff = bindings.key(.fastForward).map(held.contains) == true || bindings.pressed(.fastForward, Pad.current)
        if ff != fastForwarding {
            fastForwarding = ff
            emulator.setFastForward(ff)
        }
        guard let pad = Pad.current else { return }
        var now = Set<String>()
        func edge(_ name: String, _ down: Bool) -> Bool {
            if down { now.insert(name) }
            return down && !padWas.contains(name)
        }
        if edge("companion", bindings.pressed(.companion, pad)) { companionToggle?() }
        if emulator.platform == .nds, !companionHasButtons {
            if edge("touch", bindings.pressed(.touchScreen, pad)) { toggleTouchScreen() }
            if edge("layout", bindings.pressed(.dsLayout, pad)) { stepDsLayout() }
        }
        if companionHasButtons {
            let stick = pad.leftThumbstick
            let b = bindings
            let buttons: [(String, Bool, CompanionButton, Bool)] = [
                ("up", b.pressed(.up, pad) || stick.yAxis.value > 0.5, .up, true),
                ("down", b.pressed(.down, pad) || stick.yAxis.value < -0.5, .down, true),
                ("left", b.pressed(.left, pad) || stick.xAxis.value < -0.5, .left, true),
                ("right", b.pressed(.right, pad) || stick.xAxis.value > 0.5, .right, true),
                ("a", b.pressed(.a, pad), .a, false), ("b", b.pressed(.b, pad), .b, false),
                ("l", b.pressed(.l, pad), .l, false), ("r", b.pressed(.r, pad), .r, false),
                ("start", b.pressed(.start, pad), .start, false),
            ]
            let t = CACurrentMediaTime()
            for (name, down, button, repeats) in buttons {
                if edge(name, down) {
                    companionPress?(button)
                    repeatAt[button] = t + 0.35
                } else if down, repeats, let at = repeatAt[button], t >= at {
                    companionPress?(button)
                    repeatAt[button] = t + 0.08
                }
            }
        }
        padWas = now
    }

    // MARK: the DS stylus

    override func mouseDown(with event: NSEvent) {
        guard emulator.platform == .nds else { return }
        let p = stagePoint(event)
        if onSplit(p) {
            splitDragging = true
            return
        }
        var x: Int32 = 0, y: Int32 = 0
        if !pkds_pen(layout, Int32(p.x), Int32(p.y), &x, &y), layout.floating {
            // A tap on the dim beside the floating touch screen closes it: the one brought up by hand, else the
            // game's own back (B), not in a battle.
            if manualTouch {
                toggleTouchScreen()
            } else if !layout.battle {
                emulator.tap(Key.b)
            }
            return
        }
        stylus(event, down: true)
    }

    override func mouseDragged(with event: NSEvent) {
        if splitDragging { return dragSplit(to: stagePoint(event)) }
        stylus(event, down: true)
    }

    override func mouseUp(with event: NSEvent) {
        if splitDragging {
            splitDragging = false
            return
        }
        stylus(event, down: false)
    }

    private func stagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        guard stage.width > 0 else { return .zero }
        return CGPoint(x: (p.x - stage.minX) / stage.width * 512, y: (stage.maxY - p.y) / stage.height * 384)
    }

    private func stylus(_ event: NSEvent, down: Bool) {
        guard emulator.platform == .nds else { return }
        let p = stagePoint(event)
        var x: Int32 = 0, y: Int32 = 0
        let on = pkds_pen(layout, Int32(p.x), Int32(p.y), &x, &y)
        if down && on {
            penDown = true
            emulator.setTouch(down: true, x: Int(x), y: Int(y))
        } else if penDown {
            penDown = down
            if !down { emulator.setTouch(down: false, x: 0, y: 0) }
        }
    }
}
