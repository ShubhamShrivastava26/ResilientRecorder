import Foundation
import ResilientRecorder
import ResilientRecorderUpload

/// Pretends to upload chunks, with a delay and occasional failures, so the retry queue can be
/// seen working without a server. Replace it with a real `ChunkUploader` in an app.
final class SimulatedUploader: ChunkUploader, @unchecked Sendable {
    private let lock = NSLock()
    private var rate = 0.3

    var failureRate: Double {
        get { lock.withLock { rate } }
        set { lock.withLock { rate = newValue } }
    }

    func upload(_ chunk: Chunk, session: RecordingSession.ID) async throws {
        try await Task.sleep(for: .milliseconds(Int.random(in: 300...1_200)))
        if Double.random(in: 0...1) < failureRate {
            throw URLError(.networkConnectionLost)
        }
    }
}
