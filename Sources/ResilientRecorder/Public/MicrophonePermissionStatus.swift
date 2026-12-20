import Foundation

/// Whether the app may use the microphone.
public enum MicrophonePermissionStatus: Sendable, Equatable {
    case granted
    case denied
    /// The user hasn't been asked yet.
    case undetermined
}

extension ResilientRecorder {
    /// The app's current microphone permission, without asking the user.
    public static var microphonePermission: MicrophonePermissionStatus {
        SystemMicrophonePermission().status
    }

    /// Asks the user for microphone access if they haven't decided yet, and returns whether
    /// recording is allowed.
    ///
    /// ``start(metadata:)`` asks by itself, but calling this first lets you choose the
    /// moment, for example after explaining why the app records.
    ///
    /// Add `NSMicrophoneUsageDescription` to the app's Info.plist. On macOS, a sandboxed app
    /// also needs the `com.apple.security.device.audio-input` entitlement.
    public static func requestMicrophonePermission() async -> Bool {
        await SystemMicrophonePermission().request()
    }
}
