import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Manifest store")
struct ManifestStoreTests {
    let directory = TemporaryDirectory()

    func makeManifest(chunkCount: Int) -> SessionManifest {
        let date = Date(timeIntervalSince1970: 1_766_000_000)
        return SessionManifest(
            id: UUID(),
            createdAt: date,
            updatedAt: date,
            status: .recording,
            format: AudioFormat(sampleRate: 48_000, channelCount: 1, bitRate: 64_000),
            chunkDuration: 10,
            chunks: (0..<chunkCount).map { offset in
                ChunkRecord(
                    index: offset + 1,
                    fileName: StorageLayout.chunkFileName(index: offset + 1),
                    duration: 10,
                    byteCount: 80_000,
                    sha256: String(repeating: "a", count: 64),
                    createdAt: date
                )
            }
        )
    }

    func manifestURL(_ name: String = StorageLayout.manifestFileName) -> URL {
        directory.url.appending(path: name)
    }

    @Test func roundTrips() throws {
        let store = ManifestStore(fileSystem: LocalFileSystem())
        let manifest = makeManifest(chunkCount: 3)
        try store.write(manifest, in: directory.url)
        #expect(try store.read(in: directory.url) == manifest)
    }

    @Test func leavesNoTemporaryFileBehind() throws {
        let store = ManifestStore(fileSystem: LocalFileSystem())
        try store.write(makeManifest(chunkCount: 1), in: directory.url)
        try store.write(makeManifest(chunkCount: 2), in: directory.url)
        #expect(FileManager.default.fileExists(atPath: manifestURL().path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: manifestURL(StorageLayout.manifestTemporaryFileName).path(percentEncoded: false)))
    }

    @Test func storesChunkFileNamesRelativeToTheSession() throws {
        let store = ManifestStore(fileSystem: LocalFileSystem())
        try store.write(makeManifest(chunkCount: 1), in: directory.url)
        let json = try String(contentsOf: manifestURL(), encoding: .utf8)
        #expect(json.contains("chunk-000001.m4a"))
        #expect(!json.contains(directory.url.path(percentEncoded: false)))
    }

    @Test("A write that dies halfway keeps the previous manifest", arguments: [
        FlakyFileSystem.Failure.durableWrite,
        FlakyFileSystem.Failure.replace,
    ])
    func failedWriteKeepsPreviousManifest(failure: FlakyFileSystem.Failure) throws {
        let fileSystem = FlakyFileSystem()
        let store = ManifestStore(fileSystem: fileSystem)
        let previous = makeManifest(chunkCount: 2)
        try store.write(previous, in: directory.url)

        fileSystem.failNext(failure)
        #expect(throws: RecorderError.self) {
            try store.write(makeManifest(chunkCount: 3), in: directory.url)
        }

        #expect(try store.read(in: directory.url) == previous)
        #expect(!FileManager.default.fileExists(atPath: manifestURL(StorageLayout.manifestTemporaryFileName).path(percentEncoded: false)))
    }

    @Test func sessionViewResolvesURLsAndOffsets() {
        let manifest = makeManifest(chunkCount: 3)
        let session = manifest.session(in: directory.url)
        #expect(session.chunks.map(\.index) == [1, 2, 3])
        #expect(session.chunks.map(\.startOffset) == [0, 10, 20])
        #expect(session.chunks[1].fileURL.lastPathComponent == "chunk-000002.m4a")
        #expect(session.chunks[1].fileURL.deletingLastPathComponent().standardizedFileURL == directory.url.standardizedFileURL)
        #expect(session.duration == 30)
        #expect(manifest.nextChunkIndex == 4)
    }
}
