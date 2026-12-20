@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import ResilientRecorder

/// These use the real AAC encoder, so they check that chunk files actually play.
@Suite("AAC chunk files")
struct AACChunkWriterTests {
    let directory = TemporaryDirectory()

    @Test func writesAReadableM4AFile() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let url = directory.url.appending(path: "test.m4a")
        let writer = try AACChunkWriter(url: url, format: format, bitRate: 64_000)
        for _ in 0..<10 {
            try writer.write(makeBuffer(format: format, frames: 4_800, amplitude: 0.5, frequency: 440))
        }
        try writer.close()

        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.fileFormat.sampleRate
        #expect(abs(duration - 1) < 0.05)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
    }

    @Test func recorderChunksAreValidAudioFiles() async throws {
        let harness = RecorderHarness(chunkDuration: 1, writerFactory: AACChunkWriterFactory())
        try await harness.recorder.start()
        harness.capture.emit(seconds: 2.2, amplitude: 0.3)
        let session = try await harness.recorder.stop()

        #expect(session.chunks.count == 3)
        for chunk in session.chunks {
            let file = try AVAudioFile(forReading: chunk.fileURL)
            let duration = Double(file.length) / file.fileFormat.sampleRate
            #expect(abs(duration - chunk.duration) < 0.05)
            #expect(chunk.byteCount > 0)
        }
    }
}
