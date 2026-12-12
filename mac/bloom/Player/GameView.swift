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
    private var serial = -1, fieldSerial = -1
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

    static let dsModes: [(Int32, String)] = [
        (Int32(PKDS_ONE), "ONE SCREEN"), (Int32(PKDS_SIDE), "SIDE BY SIDE"), (Int32(PKDS_LARGE_SMALL), "LARGE + SMALL"),
        (Int32(PKDS_PIP), "PICTURE IN PICTURE"), (Int32(PKDS_STACKED), "STACKED"),
    ]
    static let prefs = UserDefaults(suiteName: "app.bloom.Bloom") ?? .standard

    private static let shader = """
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

    private struct Uniforms {
        var part: SIMD4<Float>
        var color: SIMD4<Float> = .zero
        var mode: Int32 = 0
    }

    init(frame: CGRect, emulator: Emulator) {
        self.emulator = emulator
        let saved = Self.prefs.object(forKey: "dsLayout") as? Int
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
        emulator.setDsLayout(dsMode, manualTouch: false)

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
            (layout, fieldSerial) = emulator.takeDsLayout(fieldAfter: fieldSerial) { pixels in
                fieldTexture = upload(pixels, 256, 192, into: fieldTexture)
            }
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
        if a.top.w > 0 { quad(e, px(a.top), tex, part: Self.topPart) }
        if a.touch.w > 0 {
            if a.top.w == 512 { frame(a.touch) }
            quad(e, px(a.touch), tex, part: Self.touchPart)
        }
    }

    // MARK: DS LAYOUT and TOUCH SCREEN

    private func stepDsLayout() {
        let i = Self.dsModes.firstIndex { $0.0 == dsMode } ?? 0
        let next = Self.dsModes[(i + 1) % Self.dsModes.count]
        dsMode = next.0
        manualTouch = false
        Self.prefs.set(Int(dsMode), forKey: "dsLayout")
        emulator.setDsLayout(dsMode, manualTouch: false)
        show(next.1)
    }

    private func toggleTouchScreen() {
        guard dsMode == Int32(PKDS_ONE) || dsMode == Int32(PKDS_PIP) else { return }
        manualTouch.toggle()
        emulator.setDsLayout(dsMode, manualTouch: manualTouch)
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

    private static let keyMap: [UInt16: UInt32] = [
        126: Key.up, 125: Key.down, 123: Key.left, 124: Key.right,
        6: Key.a, 7: Key.b,                         // Z, X
        36: Key.start, 51: Key.select,              // Return, Delete
        12: Key.l, 14: Key.r,                       // Q, E
        48: Key.x, 3: Key.y,                        // Tab, F
    ]
    private static let companionKeys: [UInt16: CompanionButton] = [
        126: .up, 125: .down, 123: .left, 124: .right, 6: .a, 7: .b, 12: .l, 14: .r, 36: .start, 53: .b,
    ]
    private static let fastForwardKey: UInt16 = 49  // Space
    private static let touchKey: UInt16 = 17        // T: the DS's touch screen
    private static let layoutKey: UInt16 = 5        // G: the next DS LAYOUT
    private static let companionKey: UInt16 = 8     // C: the companion

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { return super.keyDown(with: event) }
        if event.keyCode == Self.companionKey, !event.isARepeat { companionToggle?(); return }
        if companionHasButtons {
            if let b = Self.companionKeys[event.keyCode] { companionPress?(b) }
            return
        }
        if event.isARepeat { return }
        if emulator.platform == .nds {
            if event.keyCode == Self.touchKey { return toggleTouchScreen() }
            if event.keyCode == Self.layoutKey { return stepDsLayout() }
        }
        held.insert(event.keyCode)
        updateKeys()
    }

    override func keyUp(with event: NSEvent) {
        held.remove(event.keyCode)
        updateKeys()
    }

    override func flagsChanged(with event: NSEvent) {}

    /// Opening the companion's window lets go of every key, so none stays held in the game.
    func releaseKeys() {
        held.removeAll()
        updateKeys()
    }

    private func updateKeys() {
        keyboard = held.reduce(0) { $0 | (Self.keyMap[$1] ?? 0) }
    }

    // MARK: controller

    private func controllerKeys() -> UInt32 {
        guard let pad = Pad.current else { return 0 }
        var bits: UInt32 = 0
        let stick = pad.leftThumbstick
        if pad.dpad.up.isPressed || stick.yAxis.value > 0.5 { bits |= Key.up }
        if pad.dpad.down.isPressed || stick.yAxis.value < -0.5 { bits |= Key.down }
        if pad.dpad.left.isPressed || stick.xAxis.value < -0.5 { bits |= Key.left }
        if pad.dpad.right.isPressed || stick.xAxis.value > 0.5 { bits |= Key.right }
        // The game's A is the pad's right face button, as on the consoles.
        if pad.buttonB.isPressed { bits |= Key.a }
        if pad.buttonA.isPressed { bits |= Key.b }
        if pad.buttonY.isPressed { bits |= Key.x }
        if pad.buttonX.isPressed { bits |= Key.y }
        if pad.leftShoulder.isPressed { bits |= Key.l }
        if pad.rightShoulder.isPressed { bits |= Key.r }
        // In a DS game the triggers are TOUCH SCREEN and DS LAYOUT.
        if emulator.platform != .nds {
            if pad.leftTrigger.isPressed { bits |= Key.l }
            if pad.rightTrigger.isPressed { bits |= Key.r }
        }
        if pad.buttonMenu.isPressed { bits |= Key.start }
        if pad.buttonOptions?.isPressed == true { bits |= Key.select }
        return bits
    }

    /// The controller's hotkeys and, while the companion's window is open, its buttons for the companion: pressed once
    /// on the way down, repeated while a direction is held.
    private func pollController() {
        let ff = held.contains(Self.fastForwardKey) || Pad.fastForward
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
        if edge("home", pad.buttonHome?.isPressed == true) { companionToggle?() }
        if emulator.platform == .nds, !companionHasButtons {
            if edge("lt", pad.leftTrigger.isPressed) { toggleTouchScreen() }
            if edge("rt", pad.rightTrigger.isPressed) { stepDsLayout() }
        }
        if companionHasButtons {
            let stick = pad.leftThumbstick
            let buttons: [(String, Bool, CompanionButton, Bool)] = [
                ("up", pad.dpad.up.isPressed || stick.yAxis.value > 0.5, .up, true),
                ("down", pad.dpad.down.isPressed || stick.yAxis.value < -0.5, .down, true),
                ("left", pad.dpad.left.isPressed || stick.xAxis.value < -0.5, .left, true),
                ("right", pad.dpad.right.isPressed || stick.xAxis.value > 0.5, .right, true),
                ("a", pad.buttonB.isPressed, .a, false), ("b", pad.buttonA.isPressed, .b, false),
                ("l", pad.leftShoulder.isPressed, .l, false), ("r", pad.rightShoulder.isPressed, .r, false),
                ("start", pad.buttonMenu.isPressed, .start, false),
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

    override func mouseDragged(with event: NSEvent) { stylus(event, down: true) }
    override func mouseUp(with event: NSEvent) { stylus(event, down: false) }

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
