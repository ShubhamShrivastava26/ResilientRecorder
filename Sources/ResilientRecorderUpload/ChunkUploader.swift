import ResilientRecorder

/// Sends one chunk to your server. You implement this; ``UploadQueue`` decides when to call it
/// and retries failures.
///
/// ```swift
/// struct MyUploader: ChunkUploader {
///     func upload(_ chunk: Chunk, session: RecordingSession.ID) async throws {
///         var request = URLRequest(url: URL(string: "https://example.com/sessions/\(session)/chunks/\(chunk.index)")!)
///         request.httpMethod = "PUT"
///         let (_, response) = try await URLSession.shared.upload(for: request, fromFile: chunk.fileURL)
///         guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
///         switch http.statusCode {
///         case 200..<300: return
///         case 400..<500: throw ChunkUploadError.permanent("Server rejected the chunk (\(http.statusCode)).")
///         default: throw URLError(.badServerResponse) // retried
///         }
///     }
/// }
/// ```
///
/// Return normally once the server has the chunk. Throw ``ChunkUploadError/permanent(_:)``
/// when retrying can't help; any other error is retried with backoff. The same chunk may be
/// uploaded more than once (for example if the app is killed right after an upload finishes),
/// so make the server side idempotent, keyed by session ID and chunk index.
public protocol ChunkUploader: Sendable {
    func upload(_ chunk: Chunk, session: RecordingSession.ID) async throws
}

/// Errors an uploader throws to change how the queue retries.
public enum ChunkUploadError: Error, Sendable, Equatable {
    /// Don't retry this chunk; it's dropped from the queue.
    case permanent(String)
}
