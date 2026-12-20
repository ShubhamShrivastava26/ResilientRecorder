import Foundation
import ResilientRecorder

/// Uploads chunks one at a time, in order, retrying failures with backoff.
///
/// Pending uploads are saved to disk after every change, so a crash or relaunch picks up where
/// it left off. Uploads pause while there's no suitable network, and failures while offline
/// don't count against ``RetryPolicy/maximumAttempts``.
///
/// ```swift
/// let queue = UploadQueue(uploader: MyUploader())
/// await queue.attach(to: recorder)   // every saved chunk is queued
/// await queue.resumePending()        // on launch: carry on with last run's queue
/// ```
public actor UploadQueue {
    private let uploader: any ChunkUploader
    private let policy: RetryPolicy
    private let storageDirectory: URL?
    private let fileSystem: any FileSystem
    private let network: any NetworkMonitoring
    private let sleep: @Sendable (Duration) async throws -> Void
    private let random: @Sendable () -> Double
    private let eventHub = Broadcaster<UploadEvent>(bufferingPolicy: .unbounded)

    private var pending: [PendingUpload] = []
    private var store: PendingUploadStore?
    private var worker: Task<Void, Never>?
    private var attachments: [Task<Void, Never>] = []

    /// - Parameters:
    ///   - uploader: Sends each chunk to your server.
    ///   - policy: How long to wait between retries.
    ///   - storageDirectory: The folder your recorder stores sessions in; `nil` means the
    ///     default. The queue keeps its own file there.
    ///   - allowsCellular: Whether to upload over cellular and other expensive networks.
    public init(
        uploader: some ChunkUploader,
        policy: RetryPolicy = .exponential(),
        storageDirectory: URL? = nil,
        allowsCellular: Bool = true
    ) {
        self.init(
            uploader: uploader,
            policy: policy,
            storageDirectory: storageDirectory,
            fileSystem: LocalFileSystem(),
            network: PathNetworkMonitor(allowsCellular: allowsCellular),
            sleep: { try await Task.sleep(for: $0) },
            random: { Double.random(in: 0...1) }
        )
    }

    init(
        uploader: any ChunkUploader,
        policy: RetryPolicy,
        storageDirectory: URL?,
        fileSystem: any FileSystem,
        network: any NetworkMonitoring,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        random: @escaping @Sendable () -> Double
    ) {
        self.uploader = uploader
        self.policy = policy
        self.storageDirectory = storageDirectory
        self.fileSystem = fileSystem
        self.network = network
        self.sleep = sleep
        self.random = random
    }

    deinit {
        worker?.cancel()
        attachments.forEach { $0.cancel() }
        eventHub.finish()
    }

    /// Upload progress. Each access returns a new stream; events are never dropped.
    public nonisolated var events: AsyncStream<UploadEvent> {
        eventHub.stream()
    }

    /// Number of chunks waiting to be uploaded, including one in flight.
    public var pendingCount: Int {
        try? loadIfNeeded()
        return pending.count
    }

    /// Queues every chunk the recorder saves from now on.
    public func attach(to recorder: ResilientRecorder) {
        let events = recorder.events
        attachments.append(Task { [weak self] in
            for await event in events {
                if case .chunkSaved(let chunk) = event {
                    try? await self?.enqueue(chunk)
                }
            }
        })
    }

    /// Queues one chunk, for example from a session that ``RecoveryManager`` recovered. A chunk
    /// that's already queued is ignored.
    public func enqueue(_ chunk: Chunk) throws {
        try loadIfNeeded()
        guard !pending.contains(where: { $0.chunkID == chunk.id }) else { return }
        pending.append(PendingUpload(chunk))
        try persist()
        startWorkerIfNeeded()
    }

    /// Loads the uploads left from the last run and starts working through them.
    public func resumePending() throws {
        try loadIfNeeded()
        startWorkerIfNeeded()
    }

    // MARK: - Worker

    private func startWorkerIfNeeded() {
        guard worker == nil, !pending.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        defer { worker = nil }
        while store != nil, let next = pending.first, !Task.isCancelled {
            if !network.isSatisfied {
                eventHub.yield(.waitingForNetwork)
                await network.waitUntilSatisfied()
                continue
            }
            await attempt(next)
        }
    }

    private func attempt(_ item: PendingUpload) async {
        guard let layout = store?.layout else { return }
        let chunk = item.chunk(in: layout)
        guard fileSystem.fileExists(at: chunk.fileURL) else {
            drop(item, reason: "The chunk file no longer exists.")
            return
        }

        do {
            try await uploader.upload(chunk, session: item.sessionID)
            remove(item)
            eventHub.yield(.uploaded(item.chunkID))
        } catch let error as ChunkUploadError {
            switch error {
            case .permanent(let reason): drop(item, reason: reason)
            }
        } catch is CancellationError {
            return
        } catch {
            await retry(item, after: error)
        }
    }

    private func retry(_ item: PendingUpload, after error: any Error) async {
        // A failure while offline says nothing about the chunk; wait for the network instead.
        guard network.isSatisfied else { return }

        var updated = item
        updated.failures += 1
        if let limit = policy.maximumAttempts, updated.failures >= limit {
            drop(item, reason: "Gave up after \(updated.failures) attempts: \(error.localizedDescription)")
            return
        }
        replace(item, with: updated)

        let delay = policy.delay(afterFailures: updated.failures, random: random())
        eventHub.yield(.retrying(item.chunkID, attempt: updated.failures, delay: delay))
        try? await self.sleep(delay)
    }

    // MARK: - Bookkeeping

    private func loadIfNeeded() throws {
        guard store == nil else { return }
        let layout = try StorageLayout.resolve(storageDirectory)
        let store = PendingUploadStore(layout: layout, fileSystem: fileSystem)
        let saved = store.load()
        let unsaved = pending.filter { item in !saved.contains { $0.chunkID == item.chunkID } }
        pending = saved + unsaved
        self.store = store
    }

    private func persist() throws {
        try store?.save(pending)
    }

    private func remove(_ item: PendingUpload) {
        pending.removeAll { $0.chunkID == item.chunkID }
        try? persist()
    }

    private func replace(_ item: PendingUpload, with updated: PendingUpload) {
        guard let position = pending.firstIndex(where: { $0.chunkID == item.chunkID }) else { return }
        pending[position] = updated
        try? persist()
    }

    private func drop(_ item: PendingUpload, reason: String) {
        remove(item)
        eventHub.yield(.failed(item.chunkID, reason: reason))
    }
}
