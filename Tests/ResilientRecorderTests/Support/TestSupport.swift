import Foundation
@testable import ResilientRecorder

/// A fresh folder under the system temp directory, removed when released.
final class TemporaryDirectory: @unchecked Sendable {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appending(path: "ResilientRecorderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

struct TimeoutError: Error, CustomStringConvertible {
    let description: String
}

/// Polls `condition` until it's true, failing after `timeout`.
func eventually(
    _ message: String = "condition",
    timeout: Duration = .seconds(30),
    _ condition: @Sendable () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        if clock.now >= deadline { throw TimeoutError(description: "Timed out waiting for \(message)") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Collects everything a stream sends, for later inspection.
final class StreamLog<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Element>) {
        task = Task { [weak self] in
            for await element in stream {
                self?.append(element)
            }
        }
    }

    deinit { task?.cancel() }

    var elements: [Element] { lock.withLock { storage } }

    private func append(_ element: Element) {
        lock.withLock { storage.append(element) }
    }
}

extension StreamLog where Element == RecorderEvent {
    var savedChunks: [Chunk] {
        elements.compactMap { event -> Chunk? in
            if case .chunkSaved(let chunk) = event { chunk } else { nil }
        }
    }

    var errors: [RecorderError] {
        elements.compactMap { event -> RecorderError? in
            if case .error(let error) = event { error } else { nil }
        }
    }

    var stoppedSessions: [RecordingSession] {
        elements.compactMap { event -> RecordingSession? in
            if case .stopped(let session) = event { session } else { nil }
        }
    }
}

/// A recorder wired to fakes, writing into a temporary folder.
struct RecorderHarness {
    let directory: TemporaryDirectory
    let capture: FakeAudioCapture
    let audioSession: FakeAudioSession
    let fileSystem: any FileSystem
    let registry: ActiveSessionRegistry
    let recorder: ResilientRecorder

    init(
        chunkDuration: TimeInterval = 1,
        audioFormat: AudioFormat = .default,
        capture: FakeAudioCapture = FakeAudioCapture(),
        writerFactory: any ChunkWriterFactory = FakeChunkWriterFactory(),
        fileSystem: any FileSystem = LocalFileSystem(),
        permissionGranted: Bool = true,
        resumesAfterInterruption: Bool = true,
        configure: (inout RecorderConfiguration) -> Void = { _ in }
    ) {
        let directory = TemporaryDirectory()
        let audioSession = FakeAudioSession()
        let registry = ActiveSessionRegistry()
        self.directory = directory
        self.capture = capture
        self.audioSession = audioSession
        self.fileSystem = fileSystem
        self.registry = registry
        var configuration = RecorderConfiguration(
            chunkDuration: chunkDuration,
            audioFormat: audioFormat,
            storageDirectory: directory.url,
            resumesAfterInterruption: resumesAfterInterruption
        )
        configure(&configuration)
        let environment = RecorderEnvironment(
            makeCapture: { capture },
            writerFactory: writerFactory,
            fileSystem: fileSystem,
            permission: FakePermission(granted: permissionGranted),
            audioSession: audioSession,
            registry: registry,
            now: { Date() }
        )
        recorder = ResilientRecorder(configuration: configuration, environment: environment)
    }

    var layout: StorageLayout { StorageLayout(root: directory.url) }

    func sessionDirectory(_ id: RecordingSession.ID) -> URL { layout.directory(for: id) }

    func manifest(_ id: RecordingSession.ID) throws -> SessionManifest {
        try ManifestStore(fileSystem: LocalFileSystem()).read(in: sessionDirectory(id))
    }

    func fileNames(_ id: RecordingSession.ID) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: sessionDirectory(id).path(percentEncoded: false)).sorted()
    }
}

extension RecorderHarness {
    /// A recovery manager for the same folder, as a fresh app launch would create it: with its
    /// own registry, so it doesn't know about this process's recorder.
    func recoveryAfterRelaunch(inspector: any AudioFileInspecting = FakeAudioFileInspector()) -> RecoveryManager {
        RecoveryManager(
            storageDirectory: directory.url,
            fileSystem: LocalFileSystem(),
            inspector: inspector,
            registry: ActiveSessionRegistry(),
            now: { Date() }
        )
    }

    /// A recovery manager in the same process as the recorder.
    func recoveryInSameProcess() -> RecoveryManager {
        RecoveryManager(
            storageDirectory: directory.url,
            fileSystem: LocalFileSystem(),
            inspector: FakeAudioFileInspector(),
            registry: registry,
            now: { Date() }
        )
    }
}
