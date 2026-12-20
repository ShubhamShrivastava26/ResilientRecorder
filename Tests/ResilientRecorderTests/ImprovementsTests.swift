@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Session metadata")
struct SessionMetadataTests {
    @Test func metadataIsSavedAndSurvivesACrash() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)
        let id = try await harness.recorder.start(metadata: ["title": "Standup", "team": "iOS"])
        harness.capture.emit(seconds: 1.2)
        try await eventually("a chunk") { events.savedChunks.count == 1 }

        #expect(try harness.manifest(id).metadata == ["title": "Standup", "team": "iOS"])
        let recovered = try #require(try await harness.recoveryAfterRelaunch().incompleteSessions().first)
        #expect(recovered.metadata["title"] == "Standup")

        let session = try await harness.recorder.stop()
        #expect(session.metadata == ["title": "Standup", "team": "iOS"])
    }
}

@Suite("Chunk checksums")
struct ChunkChecksumTests {
    @Test func eachChunkCarriesTheSHA256OfItsFile() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 2)
        let session = try await harness.recorder.stop()

        for chunk in session.chunks {
            #expect(chunk.sha256.count == 64)
            #expect(chunk.sha256 == (try Checksum.sha256(of: chunk.fileURL, fileSystem: LocalFileSystem())))
        }
    }

    @Test func knownDigest() throws {
        let directory = TemporaryDirectory()
        let url = directory.url.appending(path: "abc.txt")
        try Data("abc".utf8).write(to: url)
        #expect(try Checksum.sha256(of: url, fileSystem: LocalFileSystem())
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test("Recovery drops a chunk whose file was damaged")
    func recoveryDropsDamagedChunks() async throws {
        let scenario = try CrashScenario(listedChunks: 3)
        try Data("garbage".utf8).write(to: scenario.directory.appending(path: "chunk-000002.m4a"))

        let session = try #require(try await scenario.recovery.incompleteSessions().first)
        #expect(session.chunks.map(\.index) == [1, 3])
        #expect(!(try scenario.fileNames()).contains("chunk-000002.m4a"))
    }
}

@Suite("Session limits")
struct SessionLimitTests {
    @Test func stopsAtTheMaximumDuration() async throws {
        let harness = RecorderHarness(chunkDuration: 1) { $0.maximumDuration = 2.5 }
        let events = StreamLog(harness.recorder.events)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 4)

        try await eventually("stopped") { events.stoppedSessions.count == 1 }
        let session = try #require(events.stoppedSessions.first)
        #expect(abs(session.duration - 2.5) < 0.11)
        #expect(events.elements.filter { $0 == .limitReached(.duration) }.count == 1)
        let limitPosition = try #require(events.elements.firstIndex(of: .limitReached(.duration)))
        let stopPosition = try #require(events.elements.firstIndex(of: .stopped(session)))
        #expect(limitPosition < stopPosition)
        #expect(await harness.recorder.state == .idle)
    }

    @Test func theDurationLimitCountsTimeBeforeAPause() async throws {
        let harness = RecorderHarness(chunkDuration: 1) { $0.maximumDuration = 2 }
        let events = StreamLog(harness.recorder.events)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 1.5)
        try await harness.recorder.pause()
        try await harness.recorder.resume()
        harness.capture.emit(seconds: 2)

        try await eventually("stopped") { events.stoppedSessions.count == 1 }
        let session = try #require(events.stoppedSessions.first)
        #expect(abs(session.duration - 2) < 0.11)
    }

    @Test func stopsAtTheMaximumSize() async throws {
        // Each fake chunk file is a few dozen bytes; allow about two of them.
        let harness = RecorderHarness(chunkDuration: 1) { $0.maximumSize = 60 }
        let events = StreamLog(harness.recorder.events)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 5)

        try await eventually("stopped") { events.stoppedSessions.count == 1 }
        #expect(events.elements.filter { $0 == .limitReached(.size) }.count == 1)
        let session = try #require(events.stoppedSessions.first)
        #expect(session.chunks.reduce(0) { $0 + $1.byteCount } >= 60)
    }

    @Test func rejectsANonPositiveLimit() async {
        let harness = RecorderHarness { $0.maximumDuration = 0 }
        await #expect(throws: RecorderError.self) { try await harness.recorder.start() }
    }
}

@Suite("Disk space guard")
struct DiskSpaceGuardTests {
    @Test func refusesToStartWhenTheDiskIsNearlyFull() async throws {
        let fileSystem = FlakyFileSystem()
        fileSystem.setAvailableCapacity(50_000_000)
        let harness = RecorderHarness(fileSystem: fileSystem)

        await #expect(throws: RecorderError.insufficientDiskSpace) {
            try await harness.recorder.start()
        }
        #expect(await harness.recorder.state == .idle)
    }

    @Test func stopsCleanlyWhenSpaceRunsLowWhileRecording() async throws {
        let fileSystem = FlakyFileSystem()
        let harness = RecorderHarness(chunkDuration: 1, fileSystem: fileSystem)
        let events = StreamLog(harness.recorder.events)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 1.5)
        try await eventually("a chunk") { events.savedChunks.count == 1 }

        fileSystem.setAvailableCapacity(10_000_000)
        harness.capture.emit(seconds: 0.5)

        try await eventually("stopped") { events.stoppedSessions.count == 1 }
        #expect(events.errors.contains(.insufficientDiskSpace))
        let session = try #require(events.stoppedSessions.first)
        #expect(session.chunks.map(\.index) == [1, 2])
        #expect(session.status == .finished)
    }

    @Test func canBeTurnedOff() async throws {
        let fileSystem = FlakyFileSystem()
        fileSystem.setAvailableCapacity(1)
        let harness = RecorderHarness(fileSystem: fileSystem) { $0.minimumFreeDiskSpace = nil }
        try await harness.recorder.start()
        _ = try await harness.recorder.stop()
    }
}

@Suite("Export progress")
struct ExportProgressTests {
    final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double] = []
        var all: [Double] { lock.withLock { values } }
        func append(_ value: Double) { lock.withLock { values.append(value) } }
    }

    @Test func reportsProgressEndingAtOne() async throws {
        let harness = RecorderHarness(chunkDuration: 1, writerFactory: AACChunkWriterFactory())
        try await harness.recorder.start()
        harness.capture.emit(seconds: 3, amplitude: 0.3)
        let session = try await harness.recorder.stop()

        let log = ProgressLog()
        let output = harness.directory.url.appending(path: "export.m4a")
        try await SessionExporter().export(session, to: output) { log.append($0) }

        #expect(log.all.last == 1)
        #expect(log.all.allSatisfy { (0...1).contains($0) })
        #expect(try AVAudioFile(forReading: output).length > 0)
    }
}

@Suite("Recorder model")
@MainActor
struct RecorderModelTests {
    @Test func followsTheRecorder() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let model = RecorderModel(recorder: harness.recorder)

        await model.start(metadata: ["title": "Model"])
        #expect(model.state == .recording)
        harness.capture.emit(seconds: 2.2)
        try await eventually("chunks and level") { @MainActor in
            model.chunks.count == 2 && model.level != nil
        }
        #expect(model.elapsed >= 2)

        await model.pause()
        #expect(model.state == .paused)
        await model.resume()
        #expect(model.state == .recording)

        let session = try #require(await model.stop())
        #expect(model.state == .idle)
        #expect(model.level == nil)
        #expect(session.metadata["title"] == "Model")
        try await eventually("all chunks") { @MainActor in model.chunks.count == session.chunks.count }
    }

    @Test func publishesErrorsInsteadOfThrowing() async {
        let harness = RecorderHarness(permissionGranted: false)
        let model = RecorderModel(recorder: harness.recorder)
        await model.start()
        #expect(model.lastError == .microphonePermissionDenied)
        #expect(model.state == .idle)
    }

    @Test func showsInterruptions() async throws {
        let harness = RecorderHarness()
        let model = RecorderModel(recorder: harness.recorder)
        await model.start()
        try await eventually("listening") { harness.audioSession.listenerCount > 0 }
        harness.audioSession.send(.interruptionBegan)
        try await eventually("interrupted") { @MainActor in model.state == .interrupted }
        await model.stop()
    }
}

@Suite("Microphone permission")
struct MicrophonePermissionTests {
    @Test func statusIsReadableWithoutPrompting() {
        // CI machines never grant the microphone, so only check that reading it doesn't block.
        let status = ResilientRecorder.microphonePermission
        #expect([.granted, .denied, .undetermined].contains(status))
    }
}
