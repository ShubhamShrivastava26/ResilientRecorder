import Foundation
import Testing
@testable import ResilientRecorder
@testable import ResilientRecorderUpload

@Suite("Upload queue")
struct UploadQueueTests {
    @Test func uploadsChunksInOrder() async throws {
        let harness = UploadHarness()
        let queue = harness.makeQueue()
        let chunks = try (1...3).map { try harness.makeChunk(index: $0) }

        for chunk in chunks { try await queue.enqueue(chunk) }
        try await eventually { harness.uploader.uploaded.count == 3 }

        #expect(harness.uploader.uploaded == chunks.map(\.id))
        try await eventually { await queue.pendingCount == 0 }
    }

    @Test func retriesWithExponentialBackoff() async throws {
        let harness = UploadHarness()
        let queue = harness.makeQueue()
        let log = EventLog(queue.events)
        let chunk = try harness.makeChunk(index: 1)
        harness.uploader.script(chunk.id, [.transientFailure, .transientFailure, .transientFailure])

        try await queue.enqueue(chunk)
        try await eventually { harness.uploader.uploaded == [chunk.id] }

        #expect(harness.uploader.attempts(chunk.id) == 4)
        #expect(harness.sleeper.delays == [.seconds(2), .seconds(4), .seconds(8)])
        try await eventually { log.events.contains(.uploaded(chunk.id)) }
        #expect(log.events.contains(.retrying(chunk.id, attempt: 3, delay: .seconds(8))))
    }

    @Test func dropsAChunkTheServerRejects() async throws {
        let harness = UploadHarness()
        let queue = harness.makeQueue()
        let log = EventLog(queue.events)
        let rejected = try harness.makeChunk(index: 1)
        let next = try harness.makeChunk(index: 2)
        harness.uploader.script(rejected.id, [.permanentFailure])

        try await queue.enqueue(rejected)
        try await queue.enqueue(next)
        try await eventually { harness.uploader.uploaded == [next.id] }

        #expect(harness.uploader.attempts(rejected.id) == 1)
        try await eventually { log.events.contains(.failed(rejected.id, reason: "Rejected")) }
    }

    @Test func givesUpAfterTheMaximumAttempts() async throws {
        let harness = UploadHarness()
        let queue = harness.makeQueue(policy: .exponential(jitter: 0, maximumAttempts: 3))
        let log = EventLog(queue.events)
        let chunk = try harness.makeChunk(index: 1)
        harness.uploader.script(chunk.id, Array(repeating: .transientFailure, count: 10))

        try await queue.enqueue(chunk)
        try await eventually {
            log.events.contains { if case .failed(chunk.id, _) = $0 { true } else { false } }
        }
        #expect(harness.uploader.attempts(chunk.id) == 3)
        #expect(await queue.pendingCount == 0)
    }

    @Test func waitsForTheNetworkWithoutUsingUpAttempts() async throws {
        let harness = UploadHarness(networkAvailable: false)
        let queue = harness.makeQueue(policy: .exponential(jitter: 0, maximumAttempts: 1))
        let log = EventLog(queue.events)
        let chunk = try harness.makeChunk(index: 1)

        try await queue.enqueue(chunk)
        try await eventually { log.events.contains(.waitingForNetwork) }
        #expect(harness.uploader.attempts(chunk.id) == 0)

        harness.network.set(satisfied: true)
        try await eventually { harness.uploader.uploaded == [chunk.id] }
    }

    @Test("Pending uploads survive a relaunch")
    func resumesPendingUploadsAfterRelaunch() async throws {
        let harness = UploadHarness()
        let chunks = try (1...2).map { try harness.makeChunk(index: $0) }

        // First launch: queue two chunks while offline, then the app is killed. That queue's
        // network never comes back, standing in for the dead process.
        let firstLaunch = harness.makeQueue(network: FakeNetwork(satisfied: false))
        for chunk in chunks { try await firstLaunch.enqueue(chunk) }
        #expect(await firstLaunch.pendingCount == 2)

        // Next launch: a new queue, online, picks up the saved list.
        let relaunched = harness.makeQueue()
        #expect(await relaunched.pendingCount == 2)
        try await relaunched.resumePending()
        try await eventually { harness.uploader.uploaded == chunks.map(\.id) }
    }

    @Test func ignoresAChunkThatIsAlreadyQueued() async throws {
        let harness = UploadHarness(networkAvailable: false)
        let queue = harness.makeQueue()
        let chunk = try harness.makeChunk(index: 1)
        try await queue.enqueue(chunk)
        try await queue.enqueue(chunk)
        #expect(await queue.pendingCount == 1)
    }

    @Test func dropsAChunkWhoseFileIsGone() async throws {
        let harness = UploadHarness()
        let queue = harness.makeQueue()
        let log = EventLog(queue.events)
        let chunk = try harness.makeChunk(index: 1)
        try FileManager.default.removeItem(at: chunk.fileURL)

        try await queue.enqueue(chunk)
        try await eventually {
            log.events.contains { if case .failed(chunk.id, _) = $0 { true } else { false } }
        }
        #expect(harness.uploader.attempts(chunk.id) == 0)
    }
}

@Suite("Retry policy")
struct RetryPolicyTests {
    @Test func doublesEachTimeUpToTheCap() {
        let policy = RetryPolicy.exponential(base: .seconds(2), max: .seconds(30), jitter: 0)
        let delays = (1...6).map { policy.delay(afterFailures: $0, random: 0.5) }
        #expect(delays == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30)])
    }

    @Test func jitterSpreadsTheDelayBothWays() {
        let policy = RetryPolicy.exponential(base: .seconds(10), jitter: 0.2)
        #expect(abs(seconds(policy.delay(afterFailures: 1, random: 0)) - 8) < 1e-9)
        #expect(abs(seconds(policy.delay(afterFailures: 1, random: 1)) - 12) < 1e-9)
        #expect(abs(seconds(policy.delay(afterFailures: 1, random: 0.5)) - 10) < 1e-9)
    }

    func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @Test func survivesHugeAttemptCounts() {
        let policy = RetryPolicy.exponential(max: .seconds(300), jitter: 0)
        #expect(policy.delay(afterFailures: 10_000, random: 0.5) == .seconds(300))
    }
}

@Suite("Pending upload store")
struct PendingUploadStoreTests {
    @Test func storesFileNamesNotAbsolutePaths() throws {
        let harness = UploadHarness()
        let chunk = try harness.makeChunk(index: 3)
        let store = PendingUploadStore(layout: harness.layout, fileSystem: LocalFileSystem())
        try store.save([PendingUpload(chunk)])

        let loaded = store.load()
        #expect(loaded.count == 1)
        #expect(loaded[0].fileName == "chunk-000003.m4a")
        #expect(loaded[0].chunk(in: harness.layout).fileURL.lastPathComponent == "chunk-000003.m4a")
        #expect(loaded[0].chunk(in: harness.layout).id == chunk.id)
    }
}
