import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Recorder")
struct ResilientRecorderTests {
    @Test func recordsChunksAndFinishesTheSession() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)

        let id = try await harness.recorder.start()
        harness.capture.emit(seconds: 2.5)
        let session = try await harness.recorder.stop()

        #expect(session.id == id)
        #expect(session.status == .finished)
        #expect(session.chunks.map(\.index) == [1, 2, 3])
        #expect(session.chunks.map(\.duration) == [1, 1, 0.5])
        #expect(session.chunks.map(\.startOffset) == [0, 1, 2])
        #expect(session.duration == 2.5)

        let manifest = try harness.manifest(id)
        #expect(manifest.status == .finished)
        #expect(manifest.chunks.count == 3)
        #expect(try harness.fileNames(id) == ["chunk-000001.m4a", "chunk-000002.m4a", "chunk-000003.m4a", "session.json"])

        try await eventually("stopped event") { events.stoppedSessions.count == 1 }
        #expect(events.elements.first == .started(id))
        #expect(events.savedChunks.map(\.index) == [1, 2, 3])
        #expect(events.elements.last == .stopped(session))
        #expect(await harness.recorder.state == .idle)
    }

    @Test func addsEachChunkToTheManifestAsItIsSaved() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)

        let id = try await harness.recorder.start()
        harness.capture.emit(seconds: 2.2)
        try await eventually("two chunks saved") { events.savedChunks.count == 2 }

        // Still recording: the manifest already lists the two finished chunks, and the third
        // is only a partial file.
        let manifest = try harness.manifest(id)
        #expect(manifest.status == .recording)
        #expect(manifest.chunks.map(\.fileName) == ["chunk-000001.m4a", "chunk-000002.m4a"])
        #expect(try harness.fileNames(id).contains("chunk-000003.partial.m4a"))

        _ = try await harness.recorder.stop()
    }

    @Test func storesTheInputSampleRateInTheManifest() async throws {
        let harness = RecorderHarness(capture: FakeAudioCapture(sampleRate: 44_100))
        let id = try await harness.recorder.start()
        let session = try await harness.recorder.stop()
        #expect(session.format.sampleRate == 44_100)
        #expect(try harness.manifest(id).format.sampleRate == 44_100)
    }

    @Test func pauseSavesTheChunkAndResumeContinuesTheSession() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)

        let id = try await harness.recorder.start()
        harness.capture.emit(seconds: 1.5)
        try await harness.recorder.pause()

        #expect(await harness.recorder.state == .paused)
        #expect(!harness.capture.isRunning)
        #expect(try harness.manifest(id).chunks.map(\.duration) == [1, 0.5])

        try await harness.recorder.resume()
        #expect(await harness.recorder.state == .recording)
        harness.capture.emit(seconds: 1)
        let session = try await harness.recorder.stop()

        #expect(session.chunks.map(\.index) == [1, 2, 3])
        #expect(session.chunks.map(\.startOffset) == [0, 1, 1.5])
        #expect(session.duration == 2.5)
        try await eventually("resumed event") { events.elements.contains(.resumed) }
    }

    @Test func stoppingWithoutAudioGivesAnEmptyFinishedSession() async throws {
        let harness = RecorderHarness()
        let id = try await harness.recorder.start()
        let session = try await harness.recorder.stop()
        #expect(session.chunks.isEmpty)
        #expect(try harness.fileNames(id) == ["session.json"])
    }

    @Test func deniedPermissionThrowsAndWritesNothing() async throws {
        let harness = RecorderHarness(permissionGranted: false)
        await #expect(throws: RecorderError.microphonePermissionDenied) {
            try await harness.recorder.start()
        }
        #expect(!FileManager.default.fileExists(atPath: harness.layout.sessionsDirectory.path(percentEncoded: false)))
        #expect(await harness.recorder.state == .idle)
    }

    @Test func aFailedCaptureStartCleansUp() async throws {
        let capture = FakeAudioCapture()
        capture.startError = .noInputDevice
        let harness = RecorderHarness(capture: capture)

        await #expect(throws: RecorderError.noInputDevice) {
            try await harness.recorder.start()
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: harness.layout.sessionsDirectory.path(percentEncoded: false))
        #expect(leftovers.isEmpty)
        #expect(await harness.recorder.state == .idle)
        #expect(harness.audioSession.deactivationCount == 1)
    }

    @Test func rejectsCallsThatDontFitTheCurrentState() async throws {
        let harness = RecorderHarness()
        await #expect(throws: RecorderError.notRecording) { _ = try await harness.recorder.stop() }
        await #expect(throws: RecorderError.notRecording) { try await harness.recorder.pause() }
        await #expect(throws: RecorderError.notPaused) { try await harness.recorder.resume() }

        try await harness.recorder.start()
        await #expect(throws: RecorderError.alreadyRecording) { try await harness.recorder.start() }
        await #expect(throws: RecorderError.notPaused) { try await harness.recorder.resume() }
        _ = try await harness.recorder.stop()
    }

    @Test func rejectsAnInvalidConfiguration() async {
        let harness = RecorderHarness(chunkDuration: 0.1)
        await #expect(throws: RecorderError.self) { try await harness.recorder.start() }
    }

    @Test func aWriteFailureEndsTheSessionAndKeepsSavedChunks() async throws {
        // 10 buffers make one 1-second chunk; the 16th write fails.
        let harness = RecorderHarness(
            chunkDuration: 1,
            writerFactory: FakeChunkWriterFactory(failures: WriteFailureSchedule(failAfter: 15))
        )
        let events = StreamLog(harness.recorder.events)

        try await harness.recorder.start()
        harness.capture.emit(seconds: 3)

        try await eventually("stopped after the failure") { events.stoppedSessions.count == 1 }
        #expect(events.errors.contains { if case .writeFailed = $0 { true } else { false } })
        let session = try #require(events.stoppedSessions.first)
        #expect(session.chunks.map(\.index) == [1])
        #expect(await harness.recorder.state == .idle)
    }

    @Test func publishesLevelsWhileRecording() async throws {
        let harness = RecorderHarness()
        let levels = StreamLog(harness.recorder.levels)

        try await harness.recorder.start()
        harness.capture.emit(seconds: 0.5, amplitude: 0.25)
        try await eventually("a level") { !levels.elements.isEmpty }
        let level = try #require(levels.elements.last)
        #expect(abs(level.rms - 0.25) < 0.001)
        _ = try await harness.recorder.stop()
    }

    @Test func everyListenerGetsTheEvents() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let first = StreamLog(harness.recorder.events)
        let second = StreamLog(harness.recorder.events)

        try await harness.recorder.start()
        harness.capture.emit(seconds: 1)
        _ = try await harness.recorder.stop()

        try await eventually("both listeners stopped") {
            first.stoppedSessions.count == 1 && second.stoppedSessions.count == 1
        }
        #expect(first.elements == second.elements)
    }

    @Test func marksTheSessionActiveOnlyWhileRecording() async throws {
        let harness = RecorderHarness()
        let id = try await harness.recorder.start()
        #expect(harness.registry.contains(id))
        _ = try await harness.recorder.stop()
        #expect(!harness.registry.contains(id))
    }

    @Test func activatesAndReleasesTheAudioSession() async throws {
        let harness = RecorderHarness()
        try await harness.recorder.start()
        #expect(harness.audioSession.activationCount == 1)
        _ = try await harness.recorder.stop()
        #expect(harness.audioSession.deactivationCount == 1)
    }

    @Test func canRecordAnotherSessionAfterStopping() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let firstID = try await harness.recorder.start()
        harness.capture.emit(seconds: 1)
        _ = try await harness.recorder.stop()

        let secondID = try await harness.recorder.start()
        harness.capture.emit(seconds: 1)
        let second = try await harness.recorder.stop()

        #expect(firstID != secondID)
        #expect(second.chunks.map(\.index) == [1])
    }
}
