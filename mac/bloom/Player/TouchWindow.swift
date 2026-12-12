import AppKit
import MetalKit

/// DS LAYOUT's TWO WINDOWS: the touch screen in a window of its own (one to put on a second display), the top screen
/// filling the game's. The window keeps its place and size from game to game.
@MainActor
final class TouchWindow: NSWindow {
    init(emulator: Emulator) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 512, height: 384),
                   styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
        title = "Touch Screen"
        contentAspectRatio = NSSize(width: 4, height: 3)
        contentMinSize = NSSize(width: 256, height: 192)
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenAuxiliary, .fullScreenAllowsTiling]
        contentView = TouchView(frame: CGRect(x: 0, y: 0, width: 512, height: 384), emulator: emulator)
        if !setFrameUsingName("BloomTouchScreen") { center() }
        setFrameAutosaveName("BloomTouchScreen")
    }

    // The keyboard stays with the game's window: a tap here never takes it.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The DS's bottom screen, drawn sharp at its own shape; the mouse on it is the stylus.
private final class TouchView: MTKView, MTKViewDelegate {
    private let emulator: Emulator
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    private var serial = -1
    private var picture = CGRect.zero   // in view points, bottom-left origin
    private var penDown = false

    init(frame: CGRect, emulator: Emulator) {
        self.emulator = emulator
        let device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        let library = try! device.makeLibrary(source: GameView.shader, options: nil)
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

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        serial = emulator.takeFrame(after: serial) { pixels, w, h in
            if texture?.width != w || texture?.height != h {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h,
                                                                 mipmapped: false)
                texture = device!.makeTexture(descriptor: d)
            }
            texture?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels.baseAddress!,
                             bytesPerRow: w * 4)
        }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let texture {
            let size = drawableSize
            let s = min(size.width / 256, size.height / 192)
            let w = 256 * s, h = 192 * s
            let x = ((size.width - w) / 2).rounded(), y = ((size.height - h) / 2).rounded()
            let ratio = bounds.width / max(size.width, 1)
            picture = CGRect(x: x * ratio, y: (size.height - y - h) * ratio, width: w * ratio, height: h * ratio)
            e.setRenderPipelineState(pipeline)
            e.setViewport(MTLViewport(originX: Double(x), originY: Double(y), width: Double(w), height: Double(h),
                                      znear: 0, zfar: 1))
            var u = GameView.Uniforms(part: SIMD4(0, 0.5, 1, 0.5))
            e.setVertexBytes(&u, length: MemoryLayout<GameView.Uniforms>.stride, index: 0)
            e.setFragmentBytes(&u, length: MemoryLayout<GameView.Uniforms>.stride, index: 0)
            e.setFragmentTexture(texture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        e.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    override func mouseDown(with event: NSEvent) { stylus(event, down: true) }
    override func mouseDragged(with event: NSEvent) { stylus(event, down: true) }
    override func mouseUp(with event: NSEvent) { stylus(event, down: false) }

    private func stylus(_ event: NSEvent, down: Bool) {
        let p = convert(event.locationInWindow, from: nil)
        guard picture.width > 0 else { return }
        let x = Int((p.x - picture.minX) / picture.width * 256), y = Int((picture.maxY - p.y) / picture.height * 192)
        let on = picture.contains(p)
        if down && on {
            penDown = true
            emulator.setTouch(down: true, x: x, y: y)
        } else if penDown {
            penDown = down
            if !down { emulator.setTouch(down: false, x: 0, y: 0) }
        }
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
