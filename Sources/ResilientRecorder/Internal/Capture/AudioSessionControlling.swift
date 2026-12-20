@preconcurrency import AVFoundation

/// Sets up and tears down the platform audio session around a recording.
protocol AudioSessionControlling: Sendable {
    func activate() throws
    func deactivate()
}

#if os(iOS)
/// Configures the shared `AVAudioSession` for recording.
///
/// `.playAndRecord` with `.allowBluetooth` lets AirPods and other headsets act as the
/// microphone, and `.defaultToSpeaker` keeps any playback on the speaker rather than the
/// receiver.
struct SystemAudioSession: AudioSessionControlling {
    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetooth, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            throw RecorderError.audioSessionFailed(error.localizedDescription)
        }
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#else
/// macOS has no audio session; the engine talks to the default input device directly.
struct SystemAudioSession: AudioSessionControlling {
    func activate() throws {}
    func deactivate() {}
}
#endif
