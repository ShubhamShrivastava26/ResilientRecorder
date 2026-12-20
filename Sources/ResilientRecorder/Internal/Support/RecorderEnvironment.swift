import Foundation

/// Everything the recorder talks to outside itself. Tests replace these with fakes.
struct RecorderEnvironment: Sendable {
    var makeCapture: @Sendable () -> any AudioCapturing
    var writerFactory: any ChunkWriterFactory
    var fileSystem: any FileSystem
    var permission: any MicrophonePermission
    var audioSession: any AudioSessionControlling
    var registry: ActiveSessionRegistry
    var now: @Sendable () -> Date

    static func live() -> RecorderEnvironment {
        RecorderEnvironment(
            makeCapture: { EngineAudioCapture() },
            writerFactory: AACChunkWriterFactory(),
            fileSystem: LocalFileSystem(),
            permission: SystemMicrophonePermission(),
            audioSession: SystemAudioSession(),
            registry: .shared,
            now: { Date() }
        )
    }
}
