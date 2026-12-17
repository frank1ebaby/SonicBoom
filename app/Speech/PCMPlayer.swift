// Plays 24 kHz 16-bit little-endian mono PCM chunks as they arrive, using AVAudioEngine.

import AVFoundation

/// Where synthesized audio goes. The app uses `PCMPlayer`; tests use a silent sink.
protocol AudioSink: AnyObject, Sendable {
    /// Queue a chunk for playback. Chunks may split a 16-bit sample; the sink carries the odd byte.
    func enqueue(_ pcm: Data) throws
    /// Wait until everything queued has been heard. Returns early if `stop()` is called.
    func finish() async
    /// Stop immediately and discard anything queued.
    func stop()
}

final class PCMPlayer: AudioSink, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var carry: UInt8?
    private var pending = 0
    private var stopped = false
    private var waiter: CheckedContinuation<Void, Never>?

    init(sampleRate: Double = 24000) throws {
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                               channels: 1, interleaved: false)!
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { throw SpeechError.playback("audio device") }
        node.play()
    }

    func enqueue(_ pcm: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        let (samples, nextCarry) = PCMPlayer.samples(from: pcm, carry: carry)
        carry = nextCarry
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        pending += 1
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.bufferPlayed()
        }
    }

    /// 16-bit little-endian samples → floats. A trailing odd byte is returned as the next carry.
    static func samples(from pcm: Data, carry: UInt8?) -> ([Float], UInt8?) {
        var bytes = [UInt8]()
        bytes.reserveCapacity(pcm.count + 1)
        if let carry { bytes.append(carry) }
        bytes.append(contentsOf: pcm)
        let nextCarry = bytes.count % 2 == 1 ? bytes.removeLast() : nil
        let samples = stride(from: 0, to: bytes.count, by: 2).map { i in
            Float(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)) / 32768
        }
        return (samples, nextCarry)
    }

    private func bufferPlayed() {
        lock.lock()
        pending -= 1
        let resume = pending == 0 ? waiter : nil
        if resume != nil { waiter = nil }
        lock.unlock()
        resume?.resume()
    }

    func finish() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if pending == 0 || stopped {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            stop()
        }
    }

    func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        let resume = waiter
        waiter = nil
        lock.unlock()
        node.stop()
        engine.stop()
        resume?.resume()
    }

    deinit { stop() }
}
