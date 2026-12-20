@preconcurrency import AVFoundation

/// Writes one chunk file. Used only by ``ChunkPipeline`` while it holds its lock.
protocol ChunkFileWriting: AnyObject {
    func write(_ buffer: AVAudioPCMBuffer) throws
    /// Finishes the file. An `.m4a` is unreadable until this runs, because its index is
    /// written last.
    func close() throws
}

protocol ChunkWriterFactory: Sendable {
    func makeWriter(at url: URL, format: AVAudioFormat, bitRate: Int) throws -> any ChunkFileWriting
}

/// Encodes PCM buffers to an AAC `.m4a` file with `AVAudioFile`.
final class AACChunkWriter: ChunkFileWriting {
    private var file: AVAudioFile?

    /// `format` must be deinterleaved Float32; its sample rate and channel count are used for
    /// the file too.
    init(url: URL, format: AVAudioFormat, bitRate: Int) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderBitRateKey: bitRate,
        ]
        file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard let file else { throw RecorderError.writeFailed("The chunk file is already closed.") }
        try file.write(from: buffer)
    }

    func close() throws {
        if #available(iOS 18.0, macOS 15.0, *) {
            file?.close()
        }
        // Before iOS 18 and macOS 15, AVAudioFile finishes the file when it's released.
        file = nil
    }
}

struct AACChunkWriterFactory: ChunkWriterFactory {
    func makeWriter(at url: URL, format: AVAudioFormat, bitRate: Int) throws -> any ChunkFileWriting {
        try AACChunkWriter(url: url, format: format, bitRate: bitRate)
    }
}
