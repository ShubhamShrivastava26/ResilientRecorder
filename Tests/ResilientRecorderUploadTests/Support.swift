import Foundation
@testable import ResilientRecorder
@testable import ResilientRecorderUpload

final class TemporaryDirectory: @unchecked Sendable {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appending(path: "ResilientRecorderUploadTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

struct TimeoutError: Error {}

func eventually(timeout: Duration = .seconds(30), _ condition: @Sendable () async -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        if clock.now >= deadline { throw TimeoutError() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// An uploader that fails as scripted, then succeeds.
final class ScriptedUploader: ChunkUploader, @unchecked Sendable {
    enum Outcome { case success, transientFailure, permanentFailure }

    private let lock = NSLock()
    private var script: [Chunk.ID: [Outcome]] = [:]
    private var uploadedIDs: [Chunk.ID] = []
    private var attemptsByID: [Chunk.ID: Int] = [:]

    func script(_ id: Chunk.ID, _ outcomes: [Outcome]) {
        lock.withLock { script[id] = outcomes }
    }

    var uploaded: [Chunk.ID] { lock.withLock { uploadedIDs } }
    func attempts(_ id: Chunk.ID) -> Int { lock.withLock { attemptsByID[id, default: 0] } }

    func upload(_ chunk: Chunk, session: RecordingSession.ID) async throws {
        let outcome = lock.withLock { () -> Outcome in
            attemptsByID[chunk.id, default: 0] += 1
            var outcomes = script[chunk.id] ?? []
            let next = outcomes.isEmpty ? Outcome.success : outcomes.removeFirst()
            script[chunk.id] = outcomes
            if next == .success { uploadedIDs.append(chunk.id) }
            return next
        }
        switch outcome {
        case .success: return
        case .transientFailure: throw URLError(.timedOut)
        case .permanentFailure: throw ChunkUploadError.permanent("Rejected")
        }
    }
}

/// A network the test switches on and off.
final class FakeNetwork: NetworkMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var satisfied: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(satisfied: Bool = true) { self.satisfied = satisfied }

    var isSatisfied: Bool { lock.withLock { satisfied } }

    func set(satisfied: Bool) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            self.satisfied = satisfied
            guard satisfied else { return [] }
            defer { waiters.removeAll() }
            return waiters
        }
        ready.forEach { $0.resume() }
    }

    func waitUntilSatisfied() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if satisfied { return true }
                waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

/// Records requested backoff delays and returns at once.
final class RecordingSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    var delays: [Duration] { lock.withLock { recorded } }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [weak self] delay in
            self?.lock.withLock { self?.recorded.append(delay) }
            await Task.yield()
        }
    }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UploadEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<UploadEvent>) {
        task = Task { [weak self] in
            for await event in stream { self?.append(event) }
        }
    }

    deinit { task?.cancel() }

    var events: [UploadEvent] { lock.withLock { storage } }
    private func append(_ event: UploadEvent) { lock.withLock { storage.append(event) } }
}

/// Builds chunk files on disk and queues wired to fakes.
struct UploadHarness {
    let directory = TemporaryDirectory()
    let sessionID = UUID()
    let uploader = ScriptedUploader()
    let network: FakeNetwork
    let sleeper = RecordingSleeper()

    init(networkAvailable: Bool = true) {
        network = FakeNetwork(satisfied: networkAvailable)
    }

    var layout: StorageLayout { StorageLayout(root: directory.url) }

    func makeQueue(policy: RetryPolicy = .exponential(jitter: 0), network: FakeNetwork? = nil) -> UploadQueue {
        UploadQueue(
            uploader: uploader,
            policy: policy,
            storageDirectory: directory.url,
            fileSystem: LocalFileSystem(),
            network: network ?? self.network,
            sleep: sleeper.sleep,
            random: { 0.5 }
        )
    }

    /// Writes a chunk file and returns the chunk.
    func makeChunk(index: Int) throws -> Chunk {
        let folder = layout.directory(for: sessionID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: StorageLayout.chunkFileName(index: index))
        try Data("audio \(index)".utf8).write(to: url)
        return Chunk(
            id: Chunk.ID(sessionID: sessionID, index: index),
            fileURL: url,
            duration: 10,
            startOffset: Double(index - 1) * 10,
            byteCount: 7,
            sha256: String(repeating: "0", count: 64),
            createdAt: Date(timeIntervalSince1970: 1_766_000_000)
        )
    }
}
