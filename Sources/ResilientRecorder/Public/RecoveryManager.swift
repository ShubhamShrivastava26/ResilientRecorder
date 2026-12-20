import Foundation

/// Finds sessions that never finished, because the app crashed, was killed or lost power
/// while recording, and lets the app keep or delete them.
///
/// Call it early on launch:
///
/// ```swift
/// let recovery = RecoveryManager()
/// for session in try await recovery.incompleteSessions() {
///     // Ask the user, or decide yourself:
///     let recovered = try await recovery.recover(session)
///     // or: try await recovery.discard(session)
/// }
/// ```
///
/// Sessions that a ``ResilientRecorder`` in this process is recording are never touched.
public struct RecoveryManager: Sendable {
    private let storageDirectory: URL?
    private let fileSystem: any FileSystem
    private let inspector: any AudioFileInspecting
    private let registry: ActiveSessionRegistry
    private let now: @Sendable () -> Date

    /// - Parameter storageDirectory: The folder your recorder stores sessions in. Pass the same
    ///   value as ``RecorderConfiguration/storageDirectory``; `nil` means the default folder.
    public init(storageDirectory: URL? = nil) {
        self.init(
            storageDirectory: storageDirectory,
            fileSystem: LocalFileSystem(),
            inspector: AVAudioFileInspector(),
            registry: .shared,
            now: { Date() }
        )
    }

    init(
        storageDirectory: URL?,
        fileSystem: any FileSystem,
        inspector: any AudioFileInspecting,
        registry: ActiveSessionRegistry,
        now: @escaping @Sendable () -> Date
    ) {
        self.storageDirectory = storageDirectory
        self.fileSystem = fileSystem
        self.inspector = inspector
        self.registry = registry
        self.now = now
    }

    private var store: ManifestStore { ManifestStore(fileSystem: fileSystem) }

    /// Sessions that were still recording when the app last stopped, oldest first.
    ///
    /// Before returning, each session's folder is tidied: a chunk that finished writing but
    /// missed the manifest is added back, the unfinished chunk the crash interrupted is
    /// deleted, because an unfinished `.m4a` can't be played, and a chunk whose file no longer
    /// matches its checksum is dropped.
    public func incompleteSessions() async throws -> [RecordingSession] {
        let layout = try StorageLayout.resolve(storageDirectory)
        guard fileSystem.fileExists(at: layout.sessionsDirectory) else { return [] }

        var sessions: [RecordingSession] = []
        for entry in try fileSystem.contentsOfDirectory(at: layout.sessionsDirectory) {
            guard let id = RecordingSession.ID(uuidString: entry.lastPathComponent),
                  !registry.contains(id)
            else { continue }
            // Build the path from the ID, as recover(_:) and discard(_:) do, so the same
            // session always has the same URLs.
            let directory = layout.directory(for: id)
            guard let manifest = try? store.read(in: directory),
                  manifest.status == .recording
            else { continue }
            let reconciled = try reconcile(manifest, in: directory)
            sessions.append(reconciled.session(in: directory))
        }
        return sessions.sorted { $0.createdAt < $1.createdAt }
    }

    /// Keeps an incomplete session: tidies its folder and marks it ``RecordingSession/Status/recovered``.
    /// Its chunks can then be exported or uploaded like any finished session's.
    @discardableResult
    public func recover(_ session: RecordingSession) async throws -> RecordingSession {
        let directory = try sessionDirectory(for: session.id)
        guard let manifest = try? store.read(in: directory) else {
            throw RecorderError.sessionNotFound(session.id)
        }
        var reconciled = try reconcile(manifest, in: directory)
        if reconciled.status == .recording {
            reconciled.status = .recovered
            reconciled.updatedAt = now()
            try store.write(reconciled, in: directory)
        }
        return reconciled.session(in: directory)
    }

    /// Deletes a session's folder and every chunk in it.
    public func discard(_ session: RecordingSession) async throws {
        let directory = try sessionDirectory(for: session.id)
        guard fileSystem.fileExists(at: directory) else {
            throw RecorderError.sessionNotFound(session.id)
        }
        do {
            try fileSystem.removeItem(at: directory)
        } catch {
            throw RecorderError.storageUnavailable(error.localizedDescription)
        }
    }

    /// The session's folder under the current storage location. It's looked up by ID, not
    /// taken from `session.directory`, because an iOS app's container path can change.
    private func sessionDirectory(for id: RecordingSession.ID) throws -> URL {
        guard !registry.contains(id) else {
            // A recorder in this process is still writing it.
            throw RecorderError.alreadyRecording
        }
        return try StorageLayout.resolve(storageDirectory).directory(for: id)
    }

    /// Makes the manifest and the chunk files agree, and saves the manifest if it changed.
    private func reconcile(_ manifest: SessionManifest, in directory: URL) throws -> SessionManifest {
        var manifest = manifest
        var changed = false
        let files = try fileSystem.contentsOfDirectory(at: directory)
        let names = Set(files.map(\.lastPathComponent))

        // A manifest write that died before its rename.
        if names.contains(StorageLayout.manifestTemporaryFileName) {
            try? fileSystem.removeItem(at: directory.appending(path: StorageLayout.manifestTemporaryFileName))
        }

        // Chunks the manifest lists whose files are gone or damaged.
        let intact = manifest.chunks.filter { record in
            let url = directory.appending(path: record.fileName)
            guard names.contains(record.fileName) else { return false }
            guard (try? Checksum.sha256(of: url, fileSystem: fileSystem)) == record.sha256 else {
                try? fileSystem.removeItem(at: url)
                return false
            }
            return true
        }
        if intact.count != manifest.chunks.count {
            manifest.chunks = intact
            changed = true
        }

        let listedNames = Set(manifest.chunks.map(\.fileName))
        let listedIndices = Set(manifest.chunks.map(\.index))
        let candidates = files
            .compactMap { url in StorageLayout.parseChunkFileName(url.lastPathComponent).map { (url, $0.index, $0.isPartial) } }
            .sorted { ($0.1, $0.2 ? 1 : 0) < ($1.1, $1.2 ? 1 : 0) }

        var adoptedIndices: Set<Int> = []
        for (url, index, isPartial) in candidates where !listedNames.contains(url.lastPathComponent) {
            // A second file for a chunk that's already accounted for.
            if listedIndices.contains(index) || adoptedIndices.contains(index) {
                try? fileSystem.removeItem(at: url)
                continue
            }
            guard let duration = inspector.duration(ofFileAt: url) else {
                // The chunk the crash interrupted. Without its index the file can't be played.
                try? fileSystem.removeItem(at: url)
                continue
            }
            // A finished chunk that missed the manifest: the crash came after the file was
            // closed but before the manifest was saved.
            let fileName = StorageLayout.chunkFileName(index: index)
            if isPartial {
                try fileSystem.moveItem(at: url, to: directory.appending(path: fileName))
            }
            let finalURL = directory.appending(path: fileName)
            let size = (try? fileSystem.sizeOfItem(at: finalURL)) ?? 0
            manifest.chunks.append(ChunkRecord(
                index: index,
                fileName: fileName,
                duration: duration,
                byteCount: size,
                sha256: try Checksum.sha256(of: finalURL, fileSystem: fileSystem),
                createdAt: now()
            ))
            adoptedIndices.insert(index)
            changed = true
        }

        if changed {
            manifest.chunks.sort { $0.index < $1.index }
            manifest.updatedAt = now()
            try store.write(manifest, in: directory)
        }
        return manifest
    }
}
