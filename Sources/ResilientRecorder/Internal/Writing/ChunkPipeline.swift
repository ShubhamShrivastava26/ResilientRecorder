@preconcurrency import AVFoundation

/// A chunk file that was closed and renamed to its final name.
struct ClosedChunk: Sendable, Equatable {
    let index: Int
    let fileName: String
    let frameCount: Int64
    let sampleRate: Double
    let byteCount: Int64

    var duration: TimeInterval { Double(frameCount) / sampleRate }
}

/// Turns input buffers into chunk files, from one start or resume to the next pause or stop.
///
/// It runs on the audio thread and never waits on the recorder actor: buffers are converted,
/// written and metered under a lock, and results go out through `Output` callbacks that only
/// hand values to streams.
///
/// Each chunk is written as `chunk-NNNNNN.partial.m4a`, then closed and renamed to
/// `chunk-NNNNNN.m4a` when it reaches the chunk length. The recorder adds it to the manifest
/// after that, so the manifest never points at an unfinished file.
final class ChunkPipeline: @unchecked Sendable {
    struct Output: Sendable {
        var chunkClosed: @Sendable (ClosedChunk) -> Void
        var level: @Sendable (AudioLevel) -> Void
        var failure: @Sendable (RecorderError) -> Void
        /// The session reached its maximum duration. The last chunk has been closed and
        /// reported, and the pipeline takes no more audio.
        var durationLimitReached: @Sendable () -> Void
    }

    let processingFormat: AVAudioFormat
    private let directory: URL
    private let bitRate: Int
    private let framesPerChunk: Int64
    private let framesPerLevel: Int64
    private let startOffset: TimeInterval
    /// Frames this pipeline may take before the session hits its maximum duration.
    private let frameLimit: Int64?
    private let writerFactory: any ChunkWriterFactory
    private let fileSystem: any FileSystem
    private let output: Output

    // Everything below is only touched with `lock` held.
    private let lock = NSLock()
    private var writer: (any ChunkFileWriting)?
    private var chunkIndex: Int
    private var framesInChunk: Int64 = 0
    private var totalFrames: Int64 = 0
    private var converter: AVAudioConverter?
    private var meter = LevelMeter()
    private var isStopped = false

    init(
        directory: URL,
        processingFormat: AVAudioFormat,
        bitRate: Int,
        chunkDuration: TimeInterval,
        levelInterval: TimeInterval,
        firstChunkIndex: Int,
        startOffset: TimeInterval,
        maximumDuration: TimeInterval? = nil,
        writerFactory: any ChunkWriterFactory,
        fileSystem: any FileSystem,
        output: Output
    ) {
        self.directory = directory
        self.processingFormat = processingFormat
        self.bitRate = bitRate
        self.framesPerChunk = max(1, Int64((chunkDuration * processingFormat.sampleRate).rounded()))
        self.framesPerLevel = max(1, Int64((levelInterval * processingFormat.sampleRate).rounded()))
        self.chunkIndex = firstChunkIndex
        self.startOffset = startOffset
        self.frameLimit = maximumDuration.map {
            max(0, Int64((($0 - startOffset) * processingFormat.sampleRate).rounded()))
        }
        self.writerFactory = writerFactory
        self.fileSystem = fileSystem
        self.output = output
    }

    /// Converts, writes and meters one input buffer. Called on the capture thread.
    func process(_ buffer: AVAudioPCMBuffer) {
        var closed: ClosedChunk?
        var level: AudioLevel?
        var failure: RecorderError?
        var limitReached = false

        lock.withLock {
            guard !isStopped else { return }
            do {
                guard let converted = try convert(buffer) else { return }
                (closed, level) = try append(converted)
                if let frameLimit, totalFrames >= frameLimit {
                    // Close whatever is left of the last chunk and stop taking audio.
                    if let last = try closeCurrentChunk() { closed = last }
                    isStopped = true
                    limitReached = true
                }
            } catch {
                // Stop taking audio. Saved chunks stay; the partial file is cleaned up by
                // recovery.
                isStopped = true
                writer = nil
                failure = RecorderError.wrap(error, as: RecorderError.writeFailed)
            }
        }

        if let level { output.level(level) }
        if let closed { output.chunkClosed(closed) }
        if let failure { output.failure(failure) }
        if limitReached { output.durationLimitReached() }
    }

    /// Stops taking audio and closes the chunk in progress, if it has any audio.
    /// Buffers that arrive afterwards are ignored.
    func finish() throws -> ClosedChunk? {
        try lock.withLock { () throws -> ClosedChunk? in
            guard !isStopped else { return nil }
            isStopped = true
            return try closeCurrentChunk()
        }
    }

    // MARK: - Locked helpers

    private func append(_ buffer: AVAudioPCMBuffer) throws -> (ClosedChunk?, AudioLevel?) {
        let writer = try currentWriter()
        try writer.write(buffer)

        let frames = Int64(buffer.frameLength)
        framesInChunk += frames
        totalFrames += frames

        meter.add(buffer)
        var level: AudioLevel?
        if meter.frameCount >= framesPerLevel {
            level = meter.flush(time: startOffset + Double(totalFrames) / processingFormat.sampleRate)
        }

        var closed: ClosedChunk?
        if framesInChunk >= framesPerChunk {
            closed = try closeCurrentChunk()
        }
        return (closed, level)
    }

    private func currentWriter() throws -> any ChunkFileWriting {
        if let writer { return writer }
        let url = directory.appending(path: StorageLayout.partialChunkFileName(index: chunkIndex))
        let writer = try writerFactory.makeWriter(at: url, format: processingFormat, bitRate: bitRate)
        self.writer = writer
        return writer
    }

    private func closeCurrentChunk() throws -> ClosedChunk? {
        guard let writer else { return nil }
        self.writer = nil
        try writer.close()

        let partialURL = directory.appending(path: StorageLayout.partialChunkFileName(index: chunkIndex))
        let fileName = StorageLayout.chunkFileName(index: chunkIndex)
        let finalURL = directory.appending(path: fileName)
        try fileSystem.moveItem(at: partialURL, to: finalURL)

        let closed = ClosedChunk(
            index: chunkIndex,
            fileName: fileName,
            frameCount: framesInChunk,
            sampleRate: processingFormat.sampleRate,
            byteCount: (try? fileSystem.sizeOfItem(at: finalURL)) ?? 0
        )
        chunkIndex += 1
        framesInChunk = 0
        return closed
    }

    /// Converts a buffer to `processingFormat` (sample rate, channel count, layout).
    /// Returns `nil` for a buffer that produces no frames.
    private func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        let source = buffer.format
        if source == processingFormat { return buffer }

        // The input format can change mid-session, for example when AirPods connect.
        if converter?.inputFormat != source {
            guard let newConverter = AVAudioConverter(from: source, to: processingFormat) else {
                throw RecorderError.engineFailed("Can't convert from the input format \(source).")
            }
            newConverter.downmix = source.channelCount > processingFormat.channelCount
            converter = newConverter
        }
        guard let converter else { return nil }

        let ratio = processingFormat.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: capacity) else {
            throw RecorderError.engineFailed("Couldn't allocate a conversion buffer.")
        }

        let feed = SingleBufferFeed(buffer)
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
            guard let next = feed.take() else {
                // Keep the converter's state so resampling stays continuous across buffers.
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputStatus.pointee = .haveData
            return next
        }
        if status == .error {
            throw RecorderError.engineFailed(conversionError?.localizedDescription ?? "Audio conversion failed.")
        }
        return converted.frameLength > 0 ? converted : nil
    }
}

/// Hands one buffer to `AVAudioConverter`'s input block, then reports no more data.
private final class SingleBufferFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
