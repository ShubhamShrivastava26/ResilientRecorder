import Foundation
import ResilientRecorder

/// One chunk waiting to be uploaded, as saved on disk.
///
/// The file is stored as a name inside its session folder, not an absolute path, because an
/// iOS app's container path can change between launches.
struct PendingUpload: Codable, Sendable, Equatable {
    var sessionID: RecordingSession.ID
    var index: Int
    var fileName: String
    var duration: TimeInterval
    var startOffset: TimeInterval
    var byteCount: Int64
    var sha256: String
    var createdAt: Date
    var failures: Int = 0

    var chunkID: Chunk.ID { Chunk.ID(sessionID: sessionID, index: index) }

    init(_ chunk: Chunk) {
        sessionID = chunk.sessionID
        index = chunk.index
        fileName = chunk.fileURL.lastPathComponent
        duration = chunk.duration
        startOffset = chunk.startOffset
        byteCount = chunk.byteCount
        sha256 = chunk.sha256
        createdAt = chunk.createdAt
    }

    func chunk(in layout: StorageLayout) -> Chunk {
        Chunk(
            id: chunkID,
            fileURL: layout.directory(for: sessionID).appending(path: fileName, directoryHint: .notDirectory),
            duration: duration,
            startOffset: startOffset,
            byteCount: byteCount,
            sha256: sha256,
            createdAt: createdAt
        )
    }
}

/// Saves the queue to `<storage>/Uploads/pending.json`, atomically, after every change, so
/// pending uploads survive a crash or relaunch.
struct PendingUploadStore: Sendable {
    let layout: StorageLayout
    let fileSystem: any FileSystem

    private var directory: URL { layout.root.appending(path: "Uploads", directoryHint: .isDirectory) }
    private var fileURL: URL { directory.appending(path: "pending.json") }
    private var temporaryURL: URL { directory.appending(path: "pending.json.tmp") }

    func load() -> [PendingUpload] {
        guard let data = try? fileSystem.readData(at: fileURL) else { return [] }
        return (try? JSONDecoder.pendingUploads.decode([PendingUpload].self, from: data)) ?? []
    }

    func save(_ uploads: [PendingUpload]) throws {
        try fileSystem.createDirectory(at: directory)
        let data = try JSONEncoder.pendingUploads.encode(uploads)
        try fileSystem.writeDataDurably(data, to: temporaryURL)
        try fileSystem.replaceItem(at: fileURL, withItemAt: temporaryURL)
    }
}

private extension JSONEncoder {
    static var pendingUploads: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var pendingUploads: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
