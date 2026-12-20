import Foundation
import os

/// Fans values out to any number of `AsyncStream`s.
///
/// Each call to ``stream()`` gets its own stream with the broadcaster's buffering policy, so
/// several parts of an app can listen at once. Thread-safe, and `yield` never waits, so it can
/// be called from the audio thread.
package final class Broadcaster<Element: Sendable>: Sendable {
    private struct State: Sendable {
        var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
        var isFinished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let bufferingPolicy: AsyncStream<Element>.Continuation.BufferingPolicy

    package init(bufferingPolicy: AsyncStream<Element>.Continuation.BufferingPolicy) {
        self.bufferingPolicy = bufferingPolicy
    }

    package func stream() -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: bufferingPolicy)
        let id = UUID()
        let isFinished = state.withLock { state in
            guard !state.isFinished else { return true }
            state.continuations[id] = continuation
            return false
        }
        if isFinished {
            continuation.finish()
        } else {
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(id)
            }
        }
        return stream
    }

    package func yield(_ element: Element) {
        let continuations = state.withLock { Array($0.continuations.values) }
        for continuation in continuations {
            continuation.yield(element)
        }
    }

    package func finish() {
        let continuations = state.withLock { state in
            state.isFinished = true
            defer { state.continuations.removeAll() }
            return Array(state.continuations.values)
        }
        for continuation in continuations {
            continuation.finish()
        }
    }

    package var subscriberCount: Int {
        state.withLock { $0.continuations.count }
    }

    private func removeContinuation(_ id: UUID) {
        _ = state.withLock { $0.continuations.removeValue(forKey: id) }
    }
}
