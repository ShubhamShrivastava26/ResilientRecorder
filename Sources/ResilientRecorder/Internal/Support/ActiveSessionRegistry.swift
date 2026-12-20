import Foundation
import os

/// Sessions that a recorder in this process is writing right now.
///
/// ``RecoveryManager`` skips these, so asking for incomplete sessions while recording never
/// touches the live session's files.
final class ActiveSessionRegistry: Sendable {
    static let shared = ActiveSessionRegistry()

    private let ids = OSAllocatedUnfairLock(initialState: Set<RecordingSession.ID>())

    init() {}

    func register(_ id: RecordingSession.ID) {
        _ = ids.withLock { $0.insert(id) }
    }

    func unregister(_ id: RecordingSession.ID) {
        _ = ids.withLock { $0.remove(id) }
    }

    func contains(_ id: RecordingSession.ID) -> Bool {
        ids.withLock { $0.contains(id) }
    }
}
