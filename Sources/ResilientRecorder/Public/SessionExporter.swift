@preconcurrency import AVFoundation

/// Joins a session's chunks into one `.m4a` file.
///
/// ```swift
/// let url = FileManager.default.temporaryDirectory.appending(path: "meeting.m4a")
/// try await SessionExporter().export(session, to: url)
/// ```
public struct SessionExporter: Sendable {
    public init() {}

    /// Writes all of the session's chunks, in order, to `destination` and returns it.
    /// An existing file at `destination` is replaced.
    @discardableResult
    public func export(_ session: RecordingSession, to destination: URL) async throws -> URL {
        guard !session.chunks.isEmpty else {
            throw RecorderError.exportFailed("The session has no saved chunks.")
        }

        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw RecorderError.exportFailed("Couldn't create an audio track.")
        }

        var cursor = CMTime.zero
        for chunk in session.chunks.sorted(by: { $0.index < $1.index }) {
            let asset = AVURLAsset(url: chunk.fileURL)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw RecorderError.exportFailed("\(chunk.fileURL.lastPathComponent) has no audio.")
            }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }

        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: destination)
        }
        guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw RecorderError.exportFailed("Couldn't create an export session.")
        }

        if #available(iOS 18.0, macOS 15.0, *) {
            do {
                try await exportSession.export(to: destination, as: .m4a)
            } catch {
                throw RecorderError.exportFailed(error.localizedDescription)
            }
        } else {
            exportSession.outputURL = destination
            exportSession.outputFileType = .m4a
            await exportSession.export()
            guard exportSession.status == .completed else {
                throw RecorderError.exportFailed(exportSession.error?.localizedDescription ?? "Unknown error.")
            }
        }
        return destination
    }
}
