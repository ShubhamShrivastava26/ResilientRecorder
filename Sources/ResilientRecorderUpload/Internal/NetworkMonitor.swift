import Foundation
import Network
import os

/// Tells the queue whether it's worth trying an upload now.
protocol NetworkMonitoring: Sendable {
    var isSatisfied: Bool { get }
    /// Returns once a suitable network is available, or when the task is cancelled.
    func waitUntilSatisfied() async
}

/// `NWPathMonitor`-based monitor. A path counts as suitable when it's connected and, if
/// cellular isn't allowed, not expensive.
final class PathNetworkMonitor: NetworkMonitoring, @unchecked Sendable {
    private struct State: Sendable {
        var isSatisfied = false
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let monitor = NWPathMonitor()
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(allowsCellular: Bool) {
        monitor.pathUpdateHandler = { [weak self] path in
            let usable = path.status == .satisfied && (allowsCellular || !path.isExpensive)
            self?.update(isSatisfied: usable)
        }
        monitor.start(queue: DispatchQueue(label: "ResilientRecorderUpload.network"))
    }

    deinit {
        monitor.cancel()
        let waiters = state.withLock { state in
            defer { state.waiters.removeAll() }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume() }
    }

    var isSatisfied: Bool {
        state.withLock { $0.isSatisfied }
    }

    func waitUntilSatisfied() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.isSatisfied || Task.isCancelled { return true }
                    state.waiters[id] = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.resume()
        }
    }

    private func update(isSatisfied: Bool) {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isSatisfied = isSatisfied
            guard isSatisfied else { return [] }
            defer { state.waiters.removeAll() }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume() }
    }
}
