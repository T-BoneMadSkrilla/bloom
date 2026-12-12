import Darwin
import Foundation

/// pk_api.h's key bits and platforms (its macros and anonymous enums, spelled out for Swift).
enum Key {
    static let a: UInt32 = 1 << 0, b: UInt32 = 1 << 1, select: UInt32 = 1 << 2, start: UInt32 = 1 << 3
    static let right: UInt32 = 1 << 4, left: UInt32 = 1 << 5, up: UInt32 = 1 << 6, down: UInt32 = 1 << 7
    static let r: UInt32 = 1 << 8, l: UInt32 = 1 << 9, x: UInt32 = 1 << 10, y: UInt32 = 1 << 11
}

enum GamePlatform: Int32 {
    case none = -1, gba = 0, gb = 1, nds = 2
}

/// What the window and its menus ask of a running game, whichever engine runs it.
protocol GameSession: AnyObject {
    var rom: URL { get }
    var onStopped: (() -> Void)? { get set }
    /// Finishes the save, closes the game and calls onStopped on the main thread.
    func stop()
    func saveState(_ done: @escaping (Bool) -> Void)
    func loadState(_ done: @escaping (Bool) -> Void)
}

/// The game on its own thread: pk_api's calls all happen there, between frames. The main thread hands it keys, the
/// stylus and commands, and takes the last picture.
final class Emulator: GameSession {
    let rom: URL
    let save: URL
    let state: URL
    let backups: URL
    let audio = AudioOutput()

    private(set) var platform = GamePlatform.none
    var onStopped: (() -> Void)?

    private let lock = NSLock()
    private var frame: [UInt32] = []
    private var frameW = 0, frameH = 0
    private(set) var frameSerial = 0
    private var keys: UInt32 = 0
    private var touch: (down: Bool, x: Int, y: Int) = (false, 0, 0)
    private var commands: [() -> Void] = []
    private var running = true
    private var thread: Thread?
    private var fastForward = false
    private var pulse: (bits: UInt32, frames: Int) = (0, 0)

    // DS LAYOUT (DsLayout.h): asked for by the main thread, worked out here after each frame.
    private var dsMode = Int32(PKDS_ONE)
    private var dsManualTouch = false
    private var arrangement = PkdsArrangement()
    private var field: [UInt32] = []
    private(set) var fieldSerial = 0
    private var strip: [UInt32] = []
    private var stripSerial = 0

    init(rom: URL, data: URL) {
        self.rom = rom
        let name = rom.deletingPathExtension().lastPathComponent
        let saves = data.appendingPathComponent("saves", isDirectory: true)
        let states = data.appendingPathComponent("states", isDirectory: true)
        backups = saves.appendingPathComponent("backups", isDirectory: true)
        for d in [saves, states, backups] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        save = saves.appendingPathComponent(name + ".sav")
        state = states.appendingPathComponent(name + ".ss")
    }

    /// Opens the game and starts its thread. False when the ROM wouldn't open.
    func start() -> Bool {
        guard backupSave() else {
            FileHandle.standardError.write("Bloom: the save couldn't be backed up, so the game stays closed\n".data(using: .utf8)!)
            return false
        }
        let opened = rom.path.withCString { r in save.path.withCString { s in pk_api_init(r, s) } }
        guard opened else { return false }
        platform = GamePlatform(rawValue: pk_api_platform()) ?? .none
        if platform == .nds { rom.path.withCString { pkds_reset($0) } }
        pk_api_set_audio_rate(Double(AudioOutput.rate))
        audio.start()
        let t = Thread { [weak self] in self?.loop() }
        t.qualityOfService = .userInteractive
        t.name = "Bloom emulator"
        thread = t
        t.start()
        return true
    }

    /// Finishes the save, closes the game and calls onStopped on the main thread.
    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }

    func setKeys(_ bits: UInt32) {
        lock.lock()
        keys = bits
        lock.unlock()
    }

    /// Held: frames run as fast as they come, unheard.
    func setFastForward(_ on: Bool) {
        lock.lock()
        fastForward = on
        lock.unlock()
    }

    /// The stylus on the bottom screen, in DS pixels.
    func setTouch(down: Bool, x: Int, y: Int) {
        lock.lock()
        touch = (down, min(max(x, 0), 255), min(max(y, 0), 191))
        lock.unlock()
    }

    /// Presses [bits] for a few frames, as a tap would.
    func tap(_ bits: UInt32) {
        lock.lock()
        pulse = (bits, 6)
        lock.unlock()
    }

    func setDsLayout(_ mode: Int32, manualTouch: Bool) {
        lock.lock()
        dsMode = mode
        dsManualTouch = manualTouch
        lock.unlock()
    }

    /// Where the DS's screens go for the last picture, the field held behind a page (if it changed since [serial]) and
    /// the top screen with the battle buttons (512x384, when the arrangement's [strip], if it changed since [stripAfter]).
    func takeDsLayout(fieldAfter serial: Int, stripAfter: Int, _ useField: (UnsafeBufferPointer<UInt32>) -> Void,
                      _ useStrip: (UnsafeBufferPointer<UInt32>) -> Void) -> (PkdsArrangement, Int, Int) {
        lock.lock()
        defer { lock.unlock() }
        if fieldSerial != serial, !field.isEmpty { field.withUnsafeBufferPointer { useField($0) } }
        if arrangement.strip, stripSerial != stripAfter, !strip.isEmpty { strip.withUnsafeBufferPointer { useStrip($0) } }
        return (arrangement, fieldSerial, stripSerial)
    }

    /// The last picture, if it changed since [serial].
    func takeFrame(after serial: Int, _ use: (UnsafeBufferPointer<UInt32>, Int, Int) -> Void) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard frameSerial != serial, frameW > 0 else { return serial }
        frame.withUnsafeBufferPointer { use($0, frameW, frameH) }
        return frameSerial
    }

    var frameSize: (Int, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (frameW, frameH)
    }

    func saveState(_ done: @escaping (Bool) -> Void) {
        enqueue { [self] in
            let tmp = state.appendingPathExtension("tmp")
            var ok = tmp.path.withCString { pk_api_save_state($0) }
            if ok {
                ok = (try? FileManager.default.replaceItemAt(state, withItemAt: tmp)) != nil
                    || rename(tmp.path, state.path) == 0
            }
            DispatchQueue.main.async { done(ok) }
        }
    }

    /// A state carries the battery save too, so the save is backed up first.
    func loadState(_ done: @escaping (Bool) -> Void) {
        enqueue { [self] in
            guard FileManager.default.fileExists(atPath: state.path) else {
                DispatchQueue.main.async { done(false) }
                return
            }
            if pk_api_save_dirty() { _ = pk_api_finish_save(300) }
            let ok = backupSave() && state.path.withCString { pk_api_load_state($0) }
            DispatchQueue.main.async { done(ok) }
        }
    }

    private func enqueue(_ command: @escaping () -> Void) {
        lock.lock()
        commands.append(command)
        lock.unlock()
    }

    // MARK: the game's thread

    private func loop() {
        let hz = platform == .nds ? 33_513_982.0 / 560_190.0 : 16_777_216.0 / 280_896.0
        let frameTicks = Clock.ticks(seconds: 1 / hz)
        var deadline = mach_absolute_time()
        var frames = 0
        var heldBefore: UInt32 = 0
        while true {
            lock.lock()
            var bits = keys
            let go = running, queued = commands
            var pen = touch
            let ff = fastForward, mode = dsMode, manual = dsManualTouch
            if pulse.frames > 0 {
                bits |= pulse.bits
                pulse.frames -= 1
            }
            commands.removeAll()
            lock.unlock()
            guard go else { break }
            queued.forEach { $0() }

            let pressed = bits & ~heldBefore
            heldBefore = bits
            if platform == .nds {
                var down = false
                var x: Int32 = 0, y: Int32 = 0
                if pkds_battle_input(&bits, pressed, &down, &x, &y) { pen = (down, Int(x), Int(y)) }
            }
            pk_api_set_keys(bits)
            if platform == .nds { pk_nds_touch(pen.down, Int32(pen.x), Int32(pen.y)) }
            pk_api_run_frame()
            var count: Int32 = 0
            if let samples = pk_api_audio(&count), count > 0, !ff {
                audio.write(samples, count: Int(count))
            }
            let layout = platform == .nds ? pkds_arrange(mode, manual, bits & Key.x != 0) : PkdsArrangement()
            publishFrame(layout)

            frames += 1
            if frames % 30 == 0 { pk_api_set_audio_rate(audio.drift()) }
            if ff {
                deadline = mach_absolute_time()
                continue
            }
            deadline += frameTicks
            let now = mach_absolute_time()
            if deadline > now {
                mach_wait_until(deadline)
            } else if now - deadline > frameTicks * 4 {
                deadline = now   // fell far behind (a stall): don't race to catch up
            }
        }
        if pk_api_save_dirty() { _ = pk_api_finish_save(300) }
        pk_api_deinit()
        audio.stop()
        // Common modes: AppKit waits for a .terminateLater reply in its modal panel mode.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in self?.onStopped?() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func publishFrame(_ layout: PkdsArrangement) {
        if platform == .nds {
            guard let top = pk_nds_top(), let bottom = pk_nds_bottom() else { return }
            let n = Int(PK_NDS_W) * Int(PK_NDS_H)
            lock.lock()
            if frame.count != n * 2 { frame = [UInt32](repeating: 0, count: n * 2) }
            frame.withUnsafeMutableBufferPointer { p in
                p.baseAddress!.update(from: top, count: n)
                (p.baseAddress! + n).update(from: bottom, count: n)
            }
            arrangement = layout
            if layout.captureField {
                if field.count != n { field = [UInt32](repeating: 0, count: n) }
                field.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: top, count: n) }
                fieldSerial &+= 1
            }
            if layout.strip, let pixels = pkds_strip_pixels() {
                if strip.count != 512 * 384 { strip = [UInt32](repeating: 0, count: 512 * 384) }
                strip.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: pixels, count: 512 * 384) }
                stripSerial &+= 1
            }
            frameW = Int(PK_NDS_W)
            frameH = Int(PK_NDS_H) * 2
        } else {
            guard let video = pk_api_video() else { return }
            let w = Int(pk_api_video_width()), h = Int(pk_api_video_height())
            lock.lock()
            if frame.count != w * h { frame = [UInt32](repeating: 0, count: w * h) }
            frame.withUnsafeMutableBufferPointer { p in
                p.baseAddress!.update(from: video.assumingMemoryBound(to: UInt32.self), count: w * h)
            }
            frameW = w
            frameH = h
        }
        frameSerial &+= 1
        lock.unlock()
    }

    // MARK: save backups

    /// A copy of the battery save into backups/ before the game (or a state) can change it: a new copy only when it
    /// differs from the newest, the newest 10 kept. No save yet is nothing to back up.
    private func backupSave() -> Bool {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: save) else { return !fm.fileExists(atPath: save.path) }
        let name = save.deletingPathExtension().lastPathComponent
        let mine = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(name + ".") && $0.pathExtension == "sav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let newest = mine.last, (try? Data(contentsOf: newest)) == data { return true }
        let stamp = Clock.stamp()
        let copy = backups.appendingPathComponent("\(name).\(stamp).sav")
        guard (try? data.write(to: copy, options: .atomic)) != nil else { return false }
        for old in (mine + [copy]).dropLast(10) { try? fm.removeItem(at: old) }
        return true
    }
}

enum Clock {
    private static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()

    static func ticks(seconds: Double) -> UInt64 {
        UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
