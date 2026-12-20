import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Crash recovery")
struct RecoveryManagerTests {
    // MARK: - Simulated crash

    @Test("A crash mid-session loses only the chunk in progress")
    func recoversEverySavedChunkAfterACrash() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)

        let id = try await harness.recorder.start()
        harness.capture.emit(seconds: 3.5)
        try await eventually("three chunks saved") { events.savedChunks.count == 3 }

        // Crash: the app dies here. `stop()` never runs, chunk 4 is half written, and the
        // manifest still says "recording". A new launch has a new process and registry.
        #expect(try harness.fileNames(id).contains("chunk-000004.partial.m4a"))
        let recovery = harness.recoveryAfterRelaunch()

        let pending = try await recovery.incompleteSessions()
        let session = try #require(pending.first)
        #expect(pending.count == 1)
        #expect(session.id == id)
        #expect(session.status == .recording)
        #expect(session.chunks.map(\.index) == [1, 2, 3])
        #expect(session.duration == 3)
        #expect(try harness.fileNames(id) == ["chunk-000001.m4a", "chunk-000002.m4a", "chunk-000003.m4a", "session.json"])

        let recovered = try await recovery.recover(session)
        #expect(recovered.status == .recovered)
        #expect(recovered.chunks == session.chunks)
        #expect(try harness.manifest(id).status == .recovered)
        #expect(try await recovery.incompleteSessions().isEmpty)
    }

    @Test func leavesTheSessionBeingRecordedAlone() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let id = try await harness.recorder.start()
        harness.capture.emit(seconds: 1.5)

        let recovery = harness.recoveryInSameProcess()
        #expect(try await recovery.incompleteSessions().isEmpty)
        #expect(try harness.fileNames(id).contains("chunk-000002.partial.m4a"))

        let session = try await harness.recorder.stop()
        #expect(session.chunks.map(\.index) == [1, 2])
    }

    @Test func ignoresFinishedSessions() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 1)
        _ = try await harness.recorder.stop()

        #expect(try await harness.recoveryAfterRelaunch().incompleteSessions().isEmpty)
    }

    // MARK: - Reconciling the folder

    @Test("Adds back a chunk that was closed but never made it into the manifest")
    func adoptsAFinishedChunkMissingFromTheManifest() async throws {
        let scenario = try CrashScenario(listedChunks: 1)
        try scenario.writeChunk(index: 2, seconds: 1)                  // closed and renamed
        try scenario.writeChunk(index: 3, seconds: 0.5, partial: true) // closed, not renamed
        try scenario.writeUnfinishedChunk(index: 4)                    // interrupted

        let session = try #require(try await scenario.recovery.incompleteSessions().first)

        #expect(session.chunks.map(\.index) == [1, 2, 3])
        #expect(session.chunks.map(\.duration) == [1, 1, 0.5])
        #expect(session.chunks.map(\.startOffset) == [0, 1, 2])
        #expect(try scenario.fileNames() == ["chunk-000001.m4a", "chunk-000002.m4a", "chunk-000003.m4a", "session.json"])
        #expect(try scenario.manifest().chunks.map(\.index) == [1, 2, 3])
    }

    @Test func removesALeftoverTemporaryManifest() async throws {
        let scenario = try CrashScenario(listedChunks: 2)
        try Data("{ \"trunc".utf8).write(to: scenario.directory.appending(path: StorageLayout.manifestTemporaryFileName))

        let session = try #require(try await scenario.recovery.incompleteSessions().first)
        #expect(session.chunks.count == 2)
        #expect(!(try scenario.fileNames()).contains(StorageLayout.manifestTemporaryFileName))
    }

    @Test func dropsChunksWhoseFilesAreGone() async throws {
        let scenario = try CrashScenario(listedChunks: 3)
        try FileManager.default.removeItem(at: scenario.directory.appending(path: "chunk-000002.m4a"))

        let session = try #require(try await scenario.recovery.incompleteSessions().first)
        #expect(session.chunks.map(\.index) == [1, 3])
        #expect(session.chunks.map(\.startOffset) == [0, 1])
    }

    @Test func removesADuplicatePartialForAListedChunk() async throws {
        let scenario = try CrashScenario(listedChunks: 2)
        try scenario.writeChunk(index: 2, seconds: 1, partial: true)

        let session = try #require(try await scenario.recovery.incompleteSessions().first)
        #expect(session.chunks.map(\.index) == [1, 2])
        #expect(try scenario.fileNames() == ["chunk-000001.m4a", "chunk-000002.m4a", "session.json"])
    }

    @Test func skipsFoldersThatArentSessions() async throws {
        let scenario = try CrashScenario(listedChunks: 1)
        let sessions = scenario.layout.sessionsDirectory
        try FileManager.default.createDirectory(at: sessions.appending(path: "not-a-session"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessions.appending(path: UUID().uuidString), withIntermediateDirectories: true)

        #expect(try await scenario.recovery.incompleteSessions().map(\.id) == [scenario.id])
    }

    @Test func returnsNothingWhenNothingWasEverRecorded() async throws {
        let directory = TemporaryDirectory()
        let recovery = RecoveryManager(
            storageDirectory: directory.url,
            fileSystem: LocalFileSystem(),
            inspector: FakeAudioFileInspector(),
            registry: ActiveSessionRegistry(),
            now: { Date() }
        )
        #expect(try await recovery.incompleteSessions().isEmpty)
    }

    // MARK: - Discard

    @Test func discardDeletesTheSessionFolder() async throws {
        let scenario = try CrashScenario(listedChunks: 2)
        let session = try #require(try await scenario.recovery.incompleteSessions().first)

        try await scenario.recovery.discard(session)

        #expect(!FileManager.default.fileExists(atPath: scenario.directory.path(percentEncoded: false)))
        await #expect(throws: RecorderError.sessionNotFound(session.id)) {
            try await scenario.recovery.discard(session)
        }
    }

    @Test func refusesToTouchASessionThatIsStillRecording() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        try await harness.recorder.start()
        harness.capture.emit(seconds: 1)
        // Take a snapshot of the live session from another "process", then try to discard it
        // from this one.
        let snapshot = try #require(try await harness.recoveryAfterRelaunch().incompleteSessions().first)

        await #expect(throws: RecorderError.alreadyRecording) {
            try await harness.recoveryInSameProcess().discard(snapshot)
        }
        _ = try await harness.recorder.stop()
    }
}

/// Builds a session folder by hand, as a crash would leave it.
struct CrashScenario {
    let root = TemporaryDirectory()
    let id = UUID()
    var layout: StorageLayout { StorageLayout(root: root.url) }
    var directory: URL { layout.directory(for: id) }

    var recovery: RecoveryManager {
        RecoveryManager(
            storageDirectory: root.url,
            fileSystem: LocalFileSystem(),
            inspector: FakeAudioFileInspector(),
            registry: ActiveSessionRegistry(),
            now: { Date() }
        )
    }

    /// A session folder whose manifest lists `listedChunks` one-second chunks.
    init(listedChunks: Int) throws {
        try FileManager.default.createDirectory(at: layout.directory(for: id), withIntermediateDirectories: true)
        var records: [ChunkRecord] = []
        for index in stride(from: 1, through: listedChunks, by: 1) {
            try writeChunk(index: index, seconds: 1)
            let fileName = StorageLayout.chunkFileName(index: index)
            records.append(ChunkRecord(
                index: index,
                fileName: fileName,
                duration: 1,
                byteCount: 10,
                sha256: try Checksum.sha256(of: directory.appending(path: fileName), fileSystem: LocalFileSystem()),
                createdAt: Date()
            ))
        }
        let manifest = SessionManifest(
            id: id,
            createdAt: Date(),
            updatedAt: Date(),
            status: .recording,
            format: AudioFormat(sampleRate: 48_000),
            chunkDuration: 1,
            chunks: records
        )
        try ManifestStore(fileSystem: LocalFileSystem()).write(manifest, in: directory)
    }

    func writeChunk(index: Int, seconds: Double, partial: Bool = false) throws {
        let name = partial ? StorageLayout.partialChunkFileName(index: index) : StorageLayout.chunkFileName(index: index)
        let file = FakeAudioFile(frames: Int64(seconds * 48_000), sampleRate: 48_000)
        try JSONEncoder().encode(file).write(to: directory.appending(path: name))
    }

    func writeUnfinishedChunk(index: Int) throws {
        try Data().write(to: directory.appending(path: StorageLayout.partialChunkFileName(index: index)))
    }

    func fileNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).sorted()
    }

    func manifest() throws -> SessionManifest {
        try ManifestStore(fileSystem: LocalFileSystem()).read(in: directory)
    }
}
