import Foundation

/// A recording made of chunk files in one folder.
public struct RecordingSession: Sendable, Hashable, Identifiable {
    public typealias ID = UUID

    /// Where a session stands.
    public enum Status: String, Sendable, Codable {
        /// Still recording, or interrupted by a crash or a kill if found on a later launch.
        case recording
        /// Stopped normally.
        case finished
        /// Was incomplete and has been kept with ``RecoveryManager/recover(_:)``.
        case recovered
    }

    public let id: ID
    public let createdAt: Date
    public let updatedAt: Date
    public let status: Status
    /// The format of every chunk in the session.
    public let format: AudioFormat
    /// The folder holding the session's chunk files and manifest.
    public let directory: URL
    /// The values passed to ``ResilientRecorder/start(metadata:)``, such as a title or tags.
    public let metadata: [String: String]
    /// Saved chunks, in recording order.
    public let chunks: [Chunk]

    /// Total length of all saved chunks, in seconds.
    public var duration: TimeInterval {
        chunks.reduce(0) { $0 + $1.duration }
    }
}

/// One saved segment of a recording.
public struct Chunk: Sendable, Hashable, Identifiable {
    public struct ID: Sendable, Hashable, Codable {
        public let sessionID: RecordingSession.ID
        public let index: Int

        package init(sessionID: RecordingSession.ID, index: Int) {
            self.sessionID = sessionID
            self.index = index
        }
    }

    public let id: ID
    /// The `.m4a` file holding this chunk's audio.
    public let fileURL: URL
    /// Length of the chunk, in seconds.
    public let duration: TimeInterval
    /// Where the chunk starts within the session, in seconds.
    public let startOffset: TimeInterval
    /// Size of the file, in bytes.
    public let byteCount: Int64
    /// SHA-256 of the file, as lowercase hex. Recovery uses it to spot damaged files, and an
    /// uploader can send it so the server can verify what it received.
    public let sha256: String
    public let createdAt: Date

    package init(
        id: ID,
        fileURL: URL,
        duration: TimeInterval,
        startOffset: TimeInterval,
        byteCount: Int64,
        sha256: String,
        createdAt: Date
    ) {
        self.id = id
        self.fileURL = fileURL
        self.duration = duration
        self.startOffset = startOffset
        self.byteCount = byteCount
        self.sha256 = sha256
        self.createdAt = createdAt
    }

    public var sessionID: RecordingSession.ID { id.sessionID }
    /// Position of the chunk in the session, starting at 1.
    public var index: Int { id.index }
}
