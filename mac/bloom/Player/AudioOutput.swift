import AVFoundation
import Foundation

/// The game's sound: interleaved stereo s16 from the emulator thread into a ring, pulled by Core Audio.
final class AudioOutput {
    static let rate = 48_000
    private static let capacity = rate / 4                  // frames: a quarter second
    private static let target = Double(rate) * 0.06         // frames queued we aim for

    private let engine = AVAudioEngine()
    private var ring = [Int16](repeating: 0, count: capacity * 2)
    private var readAt = 0, writeAt = 0, filled = 0
    private let lock = NSLock()

    func start() {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(Self.rate), channels: 2)!
        let node = AVAudioSourceNode(format: format) { [unowned self] _, _, frameCount, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            let left = buffers[0].mData!.assumingMemoryBound(to: Float.self)
            let right = buffers[1].mData!.assumingMemoryBound(to: Float.self)
            self.pull(left, right, Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            FileHandle.standardError.write("Bloom: no sound (\(error.localizedDescription))\n".data(using: .utf8)!)
        }
    }

    func stop() {
        engine.stop()
    }

    /// [count] samples (left, right, ...). What doesn't fit is dropped.
    func write(_ samples: UnsafePointer<Int16>, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let frames = min(count / 2, Self.capacity - filled)
        for i in 0..<frames {
            ring[writeAt * 2] = samples[i * 2]
            ring[writeAt * 2 + 1] = samples[i * 2 + 1]
            writeAt = (writeAt + 1) % Self.capacity
        }
        filled += frames
    }

    /// The rate to resample the game to so the queue stays near its target: up to half a percent either way.
    func drift() -> Double {
        lock.lock()
        let queued = Double(filled)
        lock.unlock()
        let off = max(-1, min(1, (Self.target - queued) / Self.target))
        return Double(Self.rate) * (1 + 0.005 * off)
    }

    private func pull(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let frames = min(count, filled)
        for i in 0..<frames {
            left[i] = Float(ring[readAt * 2]) / 32768
            right[i] = Float(ring[readAt * 2 + 1]) / 32768
            readAt = (readAt + 1) % Self.capacity
        }
        filled -= frames
        for i in frames..<count {
            left[i] = 0
            right[i] = 0
        }
    }
}
