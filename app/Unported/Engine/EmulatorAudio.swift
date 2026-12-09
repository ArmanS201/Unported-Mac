// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import AVFoundation

/// Real-time audio sink for libretro cores: takes int16 interleaved stereo
/// samples from the core's audio_sample_batch callback (called inside
/// retro_run) and feeds them to AVAudioEngine via an AVAudioSourceNode.
///
/// The link between the two threads is a fixed-size lock-free ring buffer of
/// int16 samples. The libretro side writes from the runner's tick (main actor),
/// the audio side reads from CoreAudio's render thread. When the buffer fills
/// we drop the oldest samples — better a tiny audio glitch than blocking the
/// emulation thread waiting for CoreAudio to drain.
final class EmulatorAudio {
    private let engine = AVAudioEngine()
    private let sourceNode: AVAudioSourceNode
    private let format: AVAudioFormat

    private let capacity: Int           // total int16 slots in the ring
    /// nonisolated(unsafe) because the producer (libretro thread) and consumer
    /// (CoreAudio render thread) only touch this through atomic head/tail.
    nonisolated(unsafe) private var buffer: UnsafeMutableBufferPointer<Int16>
    /// Read/write positions in *samples* (each sample is one int16). They are
    /// accessed concurrently; we use OSAtomic-equivalent loads/stores via
    /// `Atomic<Int>` semantics through `Foundation`'s `OSAllocatedUnfairLock`.
    /// Simple ints under a lock are good enough at ~60 writes/second from the
    /// producer and a single reader.
    private let lock = NSLock()
    nonisolated(unsafe) private var head: Int = 0
    nonisolated(unsafe) private var tail: Int = 0

    /// Build an audio output for a given sample rate (taken from the core's
    /// retro_get_system_av_info). GB/GBA = 32 kHz typically, NES = 48 kHz,
    /// SNES = 32 kHz, etc.
    init(sampleRate: Double) {
        // 1 second of buffering at the target rate, stereo (×2 int16 per frame).
        // Way more than CoreAudio asks per render quantum (~512 frames), so a
        // momentary stall on either side doesn't drop a frame.
        let frames = max(8192, Int(sampleRate))
        self.capacity = frames * 2
        let raw = UnsafeMutablePointer<Int16>.allocate(capacity: capacity)
        raw.initialize(repeating: 0, count: capacity)
        self.buffer = UnsafeMutableBufferPointer(start: raw, count: capacity)

        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                      sampleRate: sampleRate,
                                      channels: 2,
                                      interleaved: false) else {
            fatalError("AVAudioFormat unavailable")
        }
        self.format = fmt

        // AVAudioSourceNode's render block is called on CoreAudio's real-time
        // thread. It must not allocate, lock for long, or hop actors.
        //
        // `weakSelf` MUST be a weak reference: the node is stored on `self`, so a
        // strong capture here would form a retain cycle (self → sourceNode →
        // render closure → self) and `deinit` would never run, leaking the ring
        // buffer on every game launch. We can't use a `[weak self]` capture list
        // because `self` isn't fully initialised yet (sourceNode is still being
        // assigned), so we route through a weak local that we set just after.
        weak var weakSelf: EmulatorAudio?
        let node = AVAudioSourceNode(format: fmt) { _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = weakSelf else { return noErr }
            return self.render(audioBufferList: audioBufferList, frames: Int(frameCount))
        }
        self.sourceNode = node
        weakSelf = self

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
    }

    deinit {
        engine.stop()
        buffer.baseAddress?.deallocate()
    }

    func start() {
        do { try engine.start() } catch {
            // Not fatal — silent emulator is still playable.
            NSLog("EmulatorAudio: engine.start() failed: \(error.localizedDescription)")
        }
    }

    func stop() { engine.stop() }

    // MARK: - Producer side (called from the libretro callback)

    /// Append `frames` stereo samples (2 int16 per frame, interleaved L,R,L,R…)
    /// to the ring. Drops the oldest samples on overflow (which only happens
    /// when the audio engine is paused or the host is overloaded).
    func push(_ src: UnsafePointer<Int16>, frames: Int) {
        let toWrite = frames * 2
        lock.lock()
        // `head == tail` means empty, so the ring holds at most capacity-1 samples:
        // filling it exactly would read back as empty and drop a whole second of audio.
        let available = capacity - 1 - usedLocked()
        if toWrite > available {
            // Drop the oldest by advancing the tail. Visible as a small click,
            // but better than a deadlock or a memory blowup.
            let drop = toWrite - available
            tail = (tail + drop) % capacity
        }
        let buf = buffer.baseAddress!
        for i in 0..<toWrite {
            buf[(head + i) % capacity] = src[i]
        }
        head = (head + toWrite) % capacity
        lock.unlock()
    }

    // MARK: - Consumer side (CoreAudio render thread)

    /// Pull `frames` stereo frames into the planar Float32 ABL CoreAudio gave
    /// us. Converts int16 → float on the fly. Fills with silence on underflow.
    private func render(audioBufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int) -> OSStatus {
        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        // Planar Float32, 2 channels (we set format above as non-interleaved).
        guard abl.count >= 2,
              let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
              let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }

        lock.lock()
        let toRead = min(frames * 2, usedLocked())
        let buf = buffer.baseAddress!
        var out = 0
        var idx = tail
        while out < toRead {
            let ls = Float(buf[idx]) / 32768.0
            let rs = Float(buf[(idx + 1) % capacity]) / 32768.0
            l[out / 2] = ls
            r[out / 2] = rs
            idx = (idx + 2) % capacity
            out += 2
        }
        tail = idx
        lock.unlock()

        // Fill remainder with silence on underflow.
        let producedFrames = toRead / 2
        if producedFrames < frames {
            for i in producedFrames..<frames {
                l[i] = 0
                r[i] = 0
            }
        }
        return noErr
    }

    private func usedLocked() -> Int {
        let diff = head - tail
        return diff >= 0 ? diff : (capacity + diff)
    }
}
