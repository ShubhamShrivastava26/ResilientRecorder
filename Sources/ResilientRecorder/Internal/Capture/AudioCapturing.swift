@preconcurrency import AVFoundation

/// A source of microphone audio. The live one wraps `AVAudioEngine`; tests use a fake that
/// produces buffers on demand.
protocol AudioCapturing: AnyObject, Sendable {
    /// The format buffers will arrive in. Valid once the audio session is active.
    func inputFormat() throws -> AVAudioFormat

    /// Starts delivering buffers to `handler`, on a thread the capture chooses.
    ///
    /// `onConfigurationChange` runs when the audio hardware changes under the capture, for
    /// example when a headset is connected or the default input device changes. The capture
    /// has stopped by then and must be restarted.
    func start(
        _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onConfigurationChange: @escaping @Sendable () -> Void
    ) throws

    /// Stops delivering buffers. Safe to call more than once.
    func stop()
}
