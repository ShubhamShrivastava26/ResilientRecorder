@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Session export")
struct SessionExporterTests {
    @Test func joinsAllChunksIntoOneFile() async throws {
        let harness = RecorderHarness(chunkDuration: 1, writerFactory: AACChunkWriterFactory())
        try await harness.recorder.start()
        harness.capture.emit(seconds: 2.5, amplitude: 0.3)
        let session = try await harness.recorder.stop()
        #expect(session.chunks.count == 3)

        let output = harness.directory.url.appending(path: "export.m4a")
        try await SessionExporter().export(session, to: output)

        let file = try AVAudioFile(forReading: output)
        let duration = Double(file.length) / file.fileFormat.sampleRate
        #expect(abs(duration - 2.5) < 0.15)
    }

    @Test func replacesAnExistingFile() async throws {
        let harness = RecorderHarness(chunkDuration: 1, writerFactory: AACChunkWriterFactory())
        try await harness.recorder.start()
        harness.capture.emit(seconds: 1, amplitude: 0.3)
        let session = try await harness.recorder.stop()

        let output = harness.directory.url.appending(path: "export.m4a")
        try Data("old".utf8).write(to: output)
        try await SessionExporter().export(session, to: output)
        #expect(try AVAudioFile(forReading: output).length > 0)
    }

    @Test func refusesAnEmptySession() async throws {
        let harness = RecorderHarness()
        try await harness.recorder.start()
        let session = try await harness.recorder.stop()

        await #expect(throws: RecorderError.self) {
            try await SessionExporter().export(session, to: harness.directory.url.appending(path: "empty.m4a"))
        }
    }

    @Test("Chunks recovered after a crash with the real encoder all play")
    func recoveredRealChunksArePlayable() async throws {
        let harness = RecorderHarness(chunkDuration: 1, writerFactory: AACChunkWriterFactory())
        let events = StreamLog(harness.recorder.events)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 2.5, amplitude: 0.3)
        try await eventually("two chunks saved") { events.savedChunks.count == 2 }

        // Crash without stopping, then relaunch with the real file inspector.
        let recovery = harness.recoveryAfterRelaunch(inspector: AVAudioFileInspector())
        let session = try #require(try await recovery.incompleteSessions().first)
        #expect(session.chunks.count >= 2)
        for chunk in session.chunks {
            #expect(try AVAudioFile(forReading: chunk.fileURL).length > 0)
        }
    }
}
