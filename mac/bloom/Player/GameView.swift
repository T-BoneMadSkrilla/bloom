import AppKit
import GameController
import MetalKit

/// The game's picture in Metal: the last frame as a texture, fitted to the window at its own shape, sharp pixels.
/// It also takes the keyboard, the controller and (on a DS game's bottom screen) the mouse as the stylus.
final class GameView: MTKView, MTKViewDelegate {
    private let emulator: Emulator
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    private var serial = -1
    private var picture = CGRect.zero         // where the game is drawn, in view points (bottom-left origin)
    private var keyboard: UInt32 = 0
    private var held = Set<UInt16>()
    private var fastForwarding = false

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 pos [[position]]; float2 uv; };
    vertex V vmain(uint vid [[vertex_id]]) {
        float2 p[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        float2 t[4] = { float2(0, 1), float2(1, 1), float2(0, 0), float2(1, 0) };
        V o;
        o.pos = float4(p[vid], 0, 1);
        o.uv = t[vid];
        return o;
    }
    fragment float4 fmain(V in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(filter::nearest);
        return float4(tex.sample(s, in.uv).rgb, 1);
    }
    """

    init(frame: CGRect, emulator: Emulator) {
        self.emulator = emulator
        let device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        let library = try! device.makeLibrary(source: Self.shader, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "vmain")
        desc.fragmentFunction = library.makeFunction(name: "fmain")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try! device.makeRenderPipelineState(descriptor: desc)
        super.init(frame: frame, device: device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        preferredFramesPerSecond = 60
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("not from a nib") }

    // MARK: drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        emulator.setKeys(keyboard | Self.controllerKeys())
        let ff = held.contains(Self.fastForwardKey) || Pad.fastForward
        if ff != fastForwarding {
            fastForwarding = ff
            emulator.setFastForward(ff)
        }
        serial = emulator.takeFrame(after: serial) { pixels, w, h in
            if texture?.width != w || texture?.height != h {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h,
                                                                 mipmapped: false)
                texture = device!.makeTexture(descriptor: d)
            }
            texture?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                             withBytes: pixels.baseAddress!, bytesPerRow: w * 4)
        }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let texture {
            let size = drawableSize
            let scale = min(size.width / CGFloat(texture.width), size.height / CGFloat(texture.height))
            let w = CGFloat(texture.width) * scale, h = CGFloat(texture.height) * scale
            let x = (size.width - w) / 2, y = (size.height - h) / 2
            encoder.setViewport(MTLViewport(originX: Double(x), originY: Double(y), width: Double(w), height: Double(h),
                                            znear: 0, zfar: 1))
            let ratio = bounds.width / max(size.width, 1)
            picture = CGRect(x: x * ratio, y: y * ratio, width: w * ratio, height: h * ratio)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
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
    private static let fastForwardKey: UInt16 = 49  // Space

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { return super.keyDown(with: event) }
        if event.isARepeat { return }
        held.insert(event.keyCode)
        updateKeys()
    }

    override func keyUp(with event: NSEvent) {
        held.remove(event.keyCode)
        updateKeys()
    }

    override func flagsChanged(with event: NSEvent) {}

    private func updateKeys() {
        keyboard = held.reduce(0) { $0 | (Self.keyMap[$1] ?? 0) }
    }

    // MARK: controller

    private static func controllerKeys() -> UInt32 {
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
        if pad.leftShoulder.isPressed || pad.leftTrigger.isPressed { bits |= Key.l }
        if pad.rightShoulder.isPressed || pad.rightTrigger.isPressed { bits |= Key.r }
        if pad.buttonMenu.isPressed { bits |= Key.start }
        if pad.buttonOptions?.isPressed == true { bits |= Key.select }
        return bits
    }

    // MARK: the DS stylus

    override func mouseDown(with event: NSEvent) { stylus(event, down: true) }
    override func mouseDragged(with event: NSEvent) { stylus(event, down: true) }
    override func mouseUp(with event: NSEvent) { stylus(event, down: false) }

    private func stylus(_ event: NSEvent, down: Bool) {
        guard emulator.platform == .nds, picture.width > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        // The bottom screen is the picture's lower half; DS y runs down from its top.
        let x = (p.x - picture.minX) / picture.width * 256
        let y = (picture.minY + picture.height / 2 - p.y) / (picture.height / 2) * 192
        let inside = x >= 0 && x < 256 && y >= 0 && y < 192
        emulator.setTouch(down: down && inside, x: Int(x), y: Int(y))
    }
}
