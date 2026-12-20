import Foundation

/// The on-disk record of a session. It only ever lists chunk files that are fully written.
struct SessionManifest: Codable, Sendable, Equatable {
    static let currentVersion = 1

    var version: Int = SessionManifest.currentVersion
    var id: RecordingSession.ID
    var createdAt: Date
    var updatedAt: Date
    var status: RecordingSession.Status
    /// The format chunks are written in. `sampleRate` is filled in when capture first starts.
    var format: AudioFormat
    var chunkDuration: TimeInterval
    var metadata: [String: String] = [:]
    var chunks: [ChunkRecord]

    var duration: TimeInterval {
        chunks.reduce(0) { $0 + $1.duration }
    }

    var byteCount: Int64 {
        chunks.reduce(0) { $0 + $1.byteCount }
    }

    var nextChunkIndex: Int {
        (chunks.map(\.index).max() ?? 0) + 1
    }

    /// The public view of the session, with file URLs resolved against `directory`.
    ///
    /// File names are stored relative to the session folder because an iOS app's container
    /// path can change between launches and app updates.
    func session(in directory: URL) -> RecordingSession {
        var offset: TimeInterval = 0
        var resolved: [Chunk] = []
        for record in chunks.sorted(by: { $0.index < $1.index }) {
            resolved.append(record.chunk(sessionID: id, directory: directory, startOffset: offset))
            offset += record.duration
        }
        return RecordingSession(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt,
            status: status,
            format: format,
            directory: directory,
            metadata: metadata,
            chunks: resolved
        )
    }
}

struct ChunkRecord: Codable, Sendable, Equatable {
    var index: Int
    var fileName: String
    var duration: TimeInterval
    var byteCount: Int64
    var sha256: String
    var createdAt: Date

    func chunk(sessionID: RecordingSession.ID, directory: URL, startOffset: TimeInterval) -> Chunk {
        Chunk(
            id: Chunk.ID(sessionID: sessionID, index: index),
            fileURL: directory.appending(path: fileName, directoryHint: .notDirectory),
            duration: duration,
            startOffset: startOffset,
            byteCount: byteCount,
            sha256: sha256,
            createdAt: createdAt
        )
    }
}
