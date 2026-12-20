import Foundation

/// Input loudness over a short window, delivered on ``ResilientRecorder/levels``.
public struct AudioLevel: Sendable, Equatable {
    /// Root mean square of the samples, from 0 to 1.
    public let rms: Float
    /// Largest sample magnitude, from 0 to 1.
    public let peak: Float
    /// Position in the session, in seconds, at the end of the window.
    public let time: TimeInterval

    public init(rms: Float, peak: Float, time: TimeInterval) {
        self.rms = rms
        self.peak = peak
        self.time = time
    }

    /// Loudness in decibels relative to full scale, from about -140 to 0.
    public var decibels: Float {
        20 * log10(max(rms, 1e-7))
    }

    /// Loudness mapped from -60...0 dB to 0...1, handy for meters and waveforms.
    public var normalized: Float {
        min(max((decibels + 60) / 60, 0), 1)
    }
}
