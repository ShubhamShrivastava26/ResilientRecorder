import ResilientRecorder

/// Progress of the upload queue, delivered on ``UploadQueue/events``.
public enum UploadEvent: Sendable, Equatable {
    /// The server has the chunk.
    case uploaded(Chunk.ID)
    /// An upload failed and will be tried again after `delay`.
    case retrying(Chunk.ID, attempt: Int, delay: Duration)
    /// The chunk was dropped: the uploader threw a permanent error, it ran out of attempts, or
    /// its file is gone.
    case failed(Chunk.ID, reason: String)
    /// Uploads are paused until a suitable network is available.
    case waitingForNetwork
}
