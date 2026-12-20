@preconcurrency import AVFoundation

/// Checks whether a chunk file is complete enough to play.
protocol AudioFileInspecting: Sendable {
    /// The file's duration in seconds, or `nil` if it can't be opened or holds no audio.
    func duration(ofFileAt url: URL) -> TimeInterval?
}

/// An `.m4a` written by `AVAudioFile` only becomes readable once it's closed, because its
/// index is written last. So a file that opens is a finished chunk.
struct AVAudioFileInspector: AudioFileInspecting {
    func duration(ofFileAt url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}
