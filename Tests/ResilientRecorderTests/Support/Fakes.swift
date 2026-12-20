@preconcurrency import AVFoundation
import Foundation
@testable import ResilientRecorder

/// Stands in for the microphone. Tests push buffers with `emit`.
final class FakeAudioCapture: AudioCapturing, @unchecked Sendable {
    let format: AVAudioFormat
    var startError: RecorderError?

    private let lock = NSLock()
    private var handler: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var configurationChangeHandler: (@Sendable () -> Void)?
    private var starts = 0

    init(sampleRate: Double = 48_000, channels: AVAudioChannelCount = 1) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    }

    var isRunning: Bool { lock.withLock { handler != nil } }
    var startCount: Int { lock.withLock { starts } }

    func inputFormat() throws -> AVAudioFormat { format }

    func start(
        _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onConfigurationChange: @escaping @Sendable () -> Void
    ) throws {
        try lock.withLock {
            if let startError { throw startError }
            self.handler = handler
            self.configurationChangeHandler = onConfigurationChange
            starts += 1
        }
    }

    func stop() {
        lock.withLock {
            handler = nil
            configurationChangeHandler = nil
        }
    }

    /// Behaves like `AVAudioEngine` when the hardware changes: stops, then notifies.
    func simulateConfigurationChange() {
        let notify = lock.withLock {
            let notify = configurationChangeHandler
            handler = nil
            configurationChangeHandler = nil
            return notify
        }
        notify?()
    }

    /// Delivers `seconds` of audio in buffers of `bufferFrames`, synchronously.
    func emit(seconds: Double, bufferFrames: Int = 4_800, amplitude: Float = 0.5) {
        var remaining = Int((seconds * format.sampleRate).rounded())
        while remaining > 0 {
            let frames = min(remaining, bufferFrames)
            emitBuffer(frames: frames, amplitude: amplitude)
            remaining -= frames
        }
    }

    func emitBuffer(frames: Int, amplitude: Float = 0.5) {
        let buffer = makeBuffer(format: format, frames: frames, amplitude: amplitude)
        let handler = lock.withLock { self.handler }
        handler?(buffer)
    }
}

/// A sine-wave buffer (or a constant one when `frequency` is 0).
func makeBuffer(format: AVAudioFormat, frames: Int, amplitude: Float, frequency: Double = 0) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(format.channelCount) {
        let samples = buffer.floatChannelData![channel]
        for frame in 0..<frames {
            if frequency == 0 {
                samples[frame] = amplitude
            } else {
                samples[frame] = amplitude * Float(sin(2 * .pi * frequency * Double(frame) / format.sampleRate))
            }
        }
    }
    return buffer
}

/// What `FakeChunkWriter` puts in a closed file.
struct FakeAudioFile: Codable, Equatable {
    var frames: Int64
    var sampleRate: Double

    var duration: TimeInterval { Double(frames) / sampleRate }

    static func read(_ url: URL) -> FakeAudioFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FakeAudioFile.self, from: data)
    }
}

/// Writes a small JSON file instead of AAC. Like a real `.m4a`, the file is unreadable
/// (empty) until it's closed.
final class FakeChunkWriter: ChunkFileWriting {
    private let url: URL
    private let sampleRate: Double
    private let failures: WriteFailureSchedule?
    private var frames: Int64 = 0

    init(url: URL, format: AVAudioFormat, failures: WriteFailureSchedule?) {
        self.url = url
        self.sampleRate = format.sampleRate
        self.failures = failures
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data())
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        if failures?.shouldFail() == true {
            throw RecorderError.writeFailed("Disk full (simulated)")
        }
        frames += Int64(buffer.frameLength)
    }

    func close() throws {
        let data = try JSONEncoder().encode(FakeAudioFile(frames: frames, sampleRate: sampleRate))
        try data.write(to: url)
    }
}

/// Makes the Nth buffer write fail.
final class WriteFailureSchedule: @unchecked Sendable {
    private let lock = NSLock()
    private var remainingSuccesses: Int

    init(failAfter successes: Int) {
        remainingSuccesses = successes
    }

    func shouldFail() -> Bool {
        lock.withLock {
            if remainingSuccesses <= 0 { return true }
            remainingSuccesses -= 1
            return false
        }
    }
}

struct FakeChunkWriterFactory: ChunkWriterFactory {
    var failures: WriteFailureSchedule?

    func makeWriter(at url: URL, format: AVAudioFormat, bitRate: Int) throws -> any ChunkFileWriting {
        FakeChunkWriter(url: url, format: format, failures: failures)
    }
}

struct FakePermission: MicrophonePermission {
    var granted = true
    func request() async -> Bool { granted }
}

final class FakeAudioSession: AudioSessionControlling, @unchecked Sendable {
    private let hub = Broadcaster<AudioSessionEvent>(bufferingPolicy: .unbounded)
    private let lock = NSLock()
    private var activations = 0
    private var deactivations = 0

    var activationCount: Int { lock.withLock { activations } }
    var deactivationCount: Int { lock.withLock { deactivations } }

    var listenerCount: Int { hub.subscriberCount }
    var events: AsyncStream<AudioSessionEvent> { hub.stream() }

    func activate() throws { lock.withLock { activations += 1 } }
    func deactivate() { lock.withLock { deactivations += 1 } }

    /// Delivers an event as the system would.
    func send(_ event: AudioSessionEvent) { hub.yield(event) }
}

/// Wraps the real file system and fails chosen operations.
final class FlakyFileSystem: FileSystem, @unchecked Sendable {
    enum Failure { case durableWrite, replace }

    private let base = LocalFileSystem()
    private let lock = NSLock()
    private var failure: Failure?
    private var capacity: Int64?

    /// Pretends the disk has this much free space. `nil` uses the real value.
    func setAvailableCapacity(_ bytes: Int64?) {
        lock.withLock { capacity = bytes }
    }

    func availableCapacity(at url: URL) -> Int64? {
        lock.withLock { capacity } ?? base.availableCapacity(at: url)
    }

    func failNext(_ failure: Failure?) {
        lock.withLock { self.failure = failure }
    }

    private func consume(_ kind: Failure) -> Bool {
        lock.withLock {
            guard failure == kind else { return false }
            failure = nil
            return true
        }
    }

    func createDirectory(at url: URL) throws { try base.createDirectory(at: url) }
    func contentsOfDirectory(at url: URL) throws -> [URL] { try base.contentsOfDirectory(at: url) }
    func fileExists(at url: URL) -> Bool { base.fileExists(at: url) }
    func readData(at url: URL) throws -> Data { try base.readData(at: url) }

    func writeDataDurably(_ data: Data, to url: URL) throws {
        if consume(.durableWrite) {
            // Simulate dying halfway through: leave a truncated file and fail.
            try data.prefix(data.count / 2).write(to: url)
            throw POSIXError(.EIO)
        }
        try base.writeDataDurably(data, to: url)
    }

    func replaceItem(at destination: URL, withItemAt source: URL) throws {
        if consume(.replace) { throw POSIXError(.EIO) }
        try base.replaceItem(at: destination, withItemAt: source)
    }

    func moveItem(at source: URL, to destination: URL) throws { try base.moveItem(at: source, to: destination) }
    func removeItem(at url: URL) throws { try base.removeItem(at: url) }
    func sizeOfItem(at url: URL) throws -> Int64 { try base.sizeOfItem(at: url) }
    func setProtection(_ protection: FileProtection, at url: URL) throws {}
}

/// Reads the files `FakeChunkWriter` makes. Unclosed (empty) files are unreadable.
struct FakeAudioFileInspector: AudioFileInspecting {
    func duration(ofFileAt url: URL) -> TimeInterval? {
        guard let file = FakeAudioFile.read(url), file.frames > 0 else { return nil }
        return file.duration
    }
}
