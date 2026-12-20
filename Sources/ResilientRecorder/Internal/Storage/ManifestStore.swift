import Foundation

/// Reads and writes `session.json`.
///
/// A write goes to `session.json.tmp`, is flushed to storage, then renamed over
/// `session.json`. Rename is atomic, so a crash at any point leaves either the previous
/// manifest or the new one, never a half-written file.
struct ManifestStore: Sendable {
    let fileSystem: any FileSystem

    func write(_ manifest: SessionManifest, in directory: URL) throws(RecorderError) {
        let destination = directory.appending(path: StorageLayout.manifestFileName)
        let temporary = directory.appending(path: StorageLayout.manifestTemporaryFileName)
        do {
            let data = try Self.makeEncoder().encode(manifest)
            try fileSystem.writeDataDurably(data, to: temporary)
            try fileSystem.replaceItem(at: destination, withItemAt: temporary)
        } catch {
            try? fileSystem.removeItem(at: temporary)
            throw .manifestWriteFailed(error.localizedDescription)
        }
    }

    func read(in directory: URL) throws -> SessionManifest {
        let data = try fileSystem.readData(at: directory.appending(path: StorageLayout.manifestFileName))
        return try Self.makeDecoder().decode(SessionManifest.self, from: data)
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
