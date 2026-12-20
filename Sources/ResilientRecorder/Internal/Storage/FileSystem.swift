import Foundation

/// The file operations the recorder needs, behind a protocol so tests can inject failures.
protocol FileSystem: Sendable {
    func createDirectory(at url: URL) throws
    func contentsOfDirectory(at url: URL) throws -> [URL]
    func fileExists(at url: URL) -> Bool
    func readData(at url: URL) throws -> Data
    /// Writes `data` and flushes it to storage before returning. Not atomic on its own.
    func writeDataDurably(_ data: Data, to url: URL) throws
    /// Atomically puts the file at `source` in place of `destination` (POSIX `rename`).
    /// Readers see either the old file or the new one, never a mix.
    func replaceItem(at destination: URL, withItemAt source: URL) throws
    func moveItem(at source: URL, to destination: URL) throws
    func removeItem(at url: URL) throws
    func sizeOfItem(at url: URL) throws -> Int64
    func setProtection(_ protection: FileProtection, at url: URL) throws
}

struct LocalFileSystem: FileSystem {
    func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    func readData(at url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    func writeDataDurably(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    func replaceItem(at destination: URL, withItemAt source: URL) throws {
        if rename(source.path(percentEncoded: false), destination.path(percentEncoded: false)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func moveItem(at source: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: source, to: destination)
    }

    func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    func sizeOfItem(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    func setProtection(_ protection: FileProtection, at url: URL) throws {
        #if os(iOS)
        let type: FileProtectionType = switch protection {
        case .none: .none
        case .complete: .complete
        case .completeUnlessOpen: .completeUnlessOpen
        case .completeUntilFirstUserAuthentication: .completeUntilFirstUserAuthentication
        }
        try FileManager.default.setAttributes(
            [.protectionKey: type],
            ofItemAtPath: url.path(percentEncoded: false)
        )
        #endif
    }
}
