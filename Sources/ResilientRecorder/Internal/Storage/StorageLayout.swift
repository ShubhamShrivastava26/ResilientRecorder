import Foundation

/// Where sessions live on disk and what their files are called.
///
/// ```
/// <root>/Sessions/<session UUID>/
///     session.json                 manifest, replaced atomically after every chunk
///     chunk-000001.m4a             finished chunks
///     chunk-000002.partial.m4a     the chunk being recorded
/// ```
package struct StorageLayout: Sendable, Equatable {
    package let root: URL

    package init(root: URL) {
        self.root = root
    }

    package static let manifestFileName = "session.json"
    package static let manifestTemporaryFileName = "session.json.tmp"

    package static func resolve(_ directory: URL?) throws(RecorderError) -> StorageLayout {
        if let directory { return StorageLayout(root: directory) }
        do {
            let applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            #if os(macOS)
            // Application Support is shared by every app on macOS, so keep a folder per app.
            let base = applicationSupport.appending(
                path: Bundle.main.bundleIdentifier ?? "ResilientRecorder",
                directoryHint: .isDirectory
            )
            #else
            let base = applicationSupport
            #endif
            return StorageLayout(root: base.appending(path: "ResilientRecorder", directoryHint: .isDirectory))
        } catch {
            throw .storageUnavailable(error.localizedDescription)
        }
    }

    package var sessionsDirectory: URL {
        root.appending(path: "Sessions", directoryHint: .isDirectory)
    }

    package func directory(for id: RecordingSession.ID) -> URL {
        sessionsDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    package static func chunkFileName(index: Int) -> String {
        String(format: "chunk-%06d.m4a", index)
    }

    package static func partialChunkFileName(index: Int) -> String {
        String(format: "chunk-%06d.partial.m4a", index)
    }

    /// Parses a chunk file name into its index, and whether it's a partial file.
    package static func parseChunkFileName(_ name: String) -> (index: Int, isPartial: Bool)? {
        guard name.hasPrefix("chunk-") else { return nil }
        let isPartial = name.hasSuffix(".partial.m4a")
        let suffix = isPartial ? ".partial.m4a" : ".m4a"
        guard name.hasSuffix(suffix) else { return nil }
        let digits = name.dropFirst("chunk-".count).dropLast(suffix.count)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let index = Int(digits), index > 0 else {
            return nil
        }
        return (index, isPartial)
    }
}
