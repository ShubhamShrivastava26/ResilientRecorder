import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Storage layout")
struct StorageLayoutTests {
    @Test func chunkFileNames() {
        #expect(StorageLayout.chunkFileName(index: 7) == "chunk-000007.m4a")
        #expect(StorageLayout.partialChunkFileName(index: 7) == "chunk-000007.partial.m4a")
    }

    @Test func parsesChunkFileNames() throws {
        let finished = try #require(StorageLayout.parseChunkFileName("chunk-000007.m4a"))
        #expect(finished.index == 7)
        #expect(!finished.isPartial)

        let partial = try #require(StorageLayout.parseChunkFileName("chunk-000012.partial.m4a"))
        #expect(partial.index == 12)
        #expect(partial.isPartial)
    }

    @Test(arguments: ["session.json", "chunk-.m4a", "chunk-abc.m4a", "chunk-000001.wav", "notes.m4a", "chunk-000000.m4a", "chunk-+1.m4a"])
    func ignoresOtherFiles(name: String) {
        #expect(StorageLayout.parseChunkFileName(name) == nil)
    }

    @Test func sessionsLiveUnderTheRoot() {
        let root = URL(filePath: "/tmp/recordings", directoryHint: .isDirectory)
        let layout = StorageLayout(root: root)
        let id = UUID()
        #expect(layout.directory(for: id).path(percentEncoded: false).hasSuffix("/recordings/Sessions/\(id.uuidString)/"))
    }
}
