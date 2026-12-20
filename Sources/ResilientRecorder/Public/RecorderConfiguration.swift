import Foundation

/// Settings for a ``ResilientRecorder``.
///
/// ```swift
/// let recorder = ResilientRecorder(configuration: .init(chunkDuration: 15))
/// ```
public struct RecorderConfiguration: Sendable, Equatable {
    /// Target length of each chunk, in seconds.
    ///
    /// A chunk is closed on the first audio buffer that reaches this length, so a chunk can
    /// run over by up to one buffer (about a tenth of a second). If the app crashes, at most
    /// the chunk being recorded is lost. Allowed range: 1 to 600 seconds.
    public var chunkDuration: TimeInterval

    /// The AAC format chunks are encoded in.
    public var audioFormat: AudioFormat

    /// The folder sessions are stored in.
    ///
    /// When `nil`, sessions go in `Application Support/ResilientRecorder` (on macOS, inside a
    /// folder named after the app's bundle identifier). Use the same value for
    /// ``RecoveryManager`` so it finds the sessions this recorder writes.
    public var storageDirectory: URL?

    /// Whether recording continues by itself when an interruption, such as a phone call,
    /// ends and the system says it's fine to resume. When `false`, the recorder stays
    /// interrupted until you call ``ResilientRecorder/resume()``.
    public var resumesAfterInterruption: Bool

    /// How often a new value is sent on ``ResilientRecorder/levels``, in seconds.
    public var levelUpdateInterval: TimeInterval

    /// Data protection class for session files on iOS. Ignored on macOS.
    ///
    /// The default keeps files writable while the device is locked after its first unlock,
    /// which background recording needs.
    public var fileProtection: FileProtection

    /// Whether the recorder configures and activates the shared `AVAudioSession` on iOS.
    ///
    /// Set this to `false` if your app sets the category, mode and options itself. The
    /// session must allow recording before you call ``ResilientRecorder/start(metadata:)``.
    public var managesAudioSession: Bool

    /// Free disk space, in bytes, the recorder keeps in reserve, or `nil` for no check.
    ///
    /// ``ResilientRecorder/start(metadata:)`` throws ``RecorderError/insufficientDiskSpace``
    /// when there's less. While recording, space is checked each time a chunk is saved; if it
    /// runs low, the recorder sends `.error(.insufficientDiskSpace)` and stops cleanly, keeping
    /// every chunk saved so far.
    public var minimumFreeDiskSpace: Int64?

    /// The longest a session may run, in seconds, or `nil` for no limit. When it's reached the
    /// recorder sends `.limitReached(.duration)` and stops. The session can run over by up to
    /// one audio buffer.
    public var maximumDuration: TimeInterval?

    /// The most disk space a session's chunks may use, in bytes, or `nil` for no limit.
    /// Checked as each chunk is saved; when it's reached the recorder sends
    /// `.limitReached(.size)` and stops.
    public var maximumSize: Int64?

    public init(
        chunkDuration: TimeInterval = 15,
        audioFormat: AudioFormat = .default,
        storageDirectory: URL? = nil,
        resumesAfterInterruption: Bool = true,
        levelUpdateInterval: TimeInterval = 0.05,
        fileProtection: FileProtection = .completeUntilFirstUserAuthentication,
        managesAudioSession: Bool = true,
        minimumFreeDiskSpace: Int64? = 100_000_000,
        maximumDuration: TimeInterval? = nil,
        maximumSize: Int64? = nil
    ) {
        self.chunkDuration = chunkDuration
        self.audioFormat = audioFormat
        self.storageDirectory = storageDirectory
        self.resumesAfterInterruption = resumesAfterInterruption
        self.levelUpdateInterval = levelUpdateInterval
        self.fileProtection = fileProtection
        self.managesAudioSession = managesAudioSession
        self.minimumFreeDiskSpace = minimumFreeDiskSpace
        self.maximumDuration = maximumDuration
        self.maximumSize = maximumSize
    }

    func validate() throws(RecorderError) {
        guard (1...600).contains(chunkDuration) else {
            throw .invalidConfiguration("chunkDuration must be between 1 and 600 seconds.")
        }
        guard levelUpdateInterval > 0 else {
            throw .invalidConfiguration("levelUpdateInterval must be greater than zero.")
        }
        if let maximumDuration, maximumDuration <= 0 {
            throw .invalidConfiguration("maximumDuration must be greater than zero.")
        }
        if let maximumSize, maximumSize <= 0 {
            throw .invalidConfiguration("maximumSize must be greater than zero.")
        }
        if let minimumFreeDiskSpace, minimumFreeDiskSpace < 0 {
            throw .invalidConfiguration("minimumFreeDiskSpace can't be negative.")
        }
        try audioFormat.validate()
    }
}

/// The AAC format chunks are encoded in.
public struct AudioFormat: Sendable, Hashable, Codable {
    /// Sample rate in hertz, or `nil` to use the input device's rate.
    ///
    /// When it differs from the input, audio is converted before encoding. A session keeps the
    /// rate it started with, even if the input device changes, so all its chunks match.
    public var sampleRate: Double?

    /// Number of channels: 1 (mono) or 2 (stereo). Stereo input is mixed down for mono.
    public var channelCount: Int

    /// Encoder bit rate in bits per second.
    public var bitRate: Int

    public init(sampleRate: Double? = nil, channelCount: Int = 1, bitRate: Int = 64_000) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.bitRate = bitRate
    }

    /// Mono AAC at 64 kbit/s, at the input device's sample rate.
    public static let `default` = AudioFormat()

    func validate() throws(RecorderError) {
        guard (1...2).contains(channelCount) else {
            throw .invalidConfiguration("channelCount must be 1 or 2.")
        }
        guard bitRate > 0 else {
            throw .invalidConfiguration("bitRate must be greater than zero.")
        }
        if let sampleRate, !(8_000...48_000).contains(sampleRate) {
            throw .invalidConfiguration("sampleRate must be between 8000 and 48000 Hz.")
        }
    }
}

/// Data protection class applied to session files on iOS.
public enum FileProtection: String, Sendable, Codable {
    case none
    case complete
    case completeUnlessOpen
    case completeUntilFirstUserAuthentication
}
