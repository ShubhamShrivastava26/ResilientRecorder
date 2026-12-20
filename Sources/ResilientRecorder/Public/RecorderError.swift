import Foundation

/// Errors thrown by ResilientRecorder.
public enum RecorderError: Error, Sendable, Equatable {
    case alreadyRecording
    case notRecording
    case notPaused
    case microphonePermissionDenied
    case noInputDevice
    case invalidConfiguration(String)
    case audioSessionFailed(String)
    case engineFailed(String)
    case storageUnavailable(String)
    case insufficientDiskSpace
    case writeFailed(String)
    case manifestWriteFailed(String)
    case sessionNotFound(RecordingSession.ID)
    case exportFailed(String)
}

extension RecorderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .alreadyRecording: "A recording is already in progress."
        case .notRecording: "No recording is in progress."
        case .notPaused: "The recording isn't paused or interrupted."
        case .microphonePermissionDenied: "Microphone access was denied."
        case .noInputDevice: "No audio input device is available."
        case .invalidConfiguration(let reason): "Invalid configuration: \(reason)"
        case .audioSessionFailed(let reason): "The audio session couldn't be set up: \(reason)"
        case .engineFailed(let reason): "The audio engine failed: \(reason)"
        case .storageUnavailable(let reason): "The storage folder isn't available: \(reason)"
        case .insufficientDiskSpace: "There isn't enough free disk space to keep recording."
        case .writeFailed(let reason): "Writing audio failed: \(reason)"
        case .manifestWriteFailed(let reason): "Saving the session manifest failed: \(reason)"
        case .sessionNotFound(let id): "No session was found with ID \(id)."
        case .exportFailed(let reason): "Exporting the session failed: \(reason)"
        }
    }
}

extension RecorderError {
    /// Wraps any error as a `RecorderError`, keeping it unchanged if it already is one.
    static func wrap(_ error: any Error, as make: (String) -> RecorderError) -> RecorderError {
        (error as? RecorderError) ?? make(error.localizedDescription)
    }
}
