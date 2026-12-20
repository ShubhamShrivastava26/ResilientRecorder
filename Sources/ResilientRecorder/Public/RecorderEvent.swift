import Foundation

/// Something that happened while recording, delivered on ``ResilientRecorder/events``.
public enum RecorderEvent: Sendable, Equatable {
    /// A new session started.
    case started(RecordingSession.ID)
    /// A chunk was closed, written to disk and added to the session manifest.
    case chunkSaved(Chunk)
    /// Recording stopped because something else took the audio. The chunk in progress was
    /// saved first.
    case interrupted(InterruptionReason)
    /// Recording continued, in a new chunk, after a pause or an interruption.
    case resumed
    /// The audio input changed, for example AirPods were connected or removed.
    case routeChanged(RouteChange)
    /// The session reached ``RecorderConfiguration/maximumDuration`` or
    /// ``RecorderConfiguration/maximumSize``. `.stopped` follows.
    case limitReached(RecordingLimit)
    /// The session ended and its manifest is marked finished.
    case stopped(RecordingSession)
    /// Something went wrong. Chunks saved before the error stay on disk.
    case error(RecorderError)
}

/// Why recording was interrupted.
public enum InterruptionReason: Sendable, Equatable {
    /// A phone call, Siri, an alarm or another app took the audio session.
    case audioSessionInterrupted
    /// The system's media services were reset. The recorder rebuilds its audio engine.
    case mediaServicesReset
}

/// How the audio input changed.
public enum RouteChange: Sendable, Equatable {
    /// A new input became available, such as a headset microphone.
    case newDeviceAvailable
    /// The input in use went away, such as AirPods being removed.
    case oldDeviceUnavailable
    /// The audio hardware changed in some other way.
    case configurationChanged
}

/// A session limit set in ``RecorderConfiguration``.
public enum RecordingLimit: Sendable, Equatable {
    case duration
    case size
}

/// What a ``ResilientRecorder`` is doing.
public enum RecorderState: Sendable, Equatable {
    case idle
    case recording
    case paused
    case interrupted
}
