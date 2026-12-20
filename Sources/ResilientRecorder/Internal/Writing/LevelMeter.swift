@preconcurrency import AVFoundation
import Accelerate

/// Accumulates RMS and peak over deinterleaved Float32 buffers.
struct LevelMeter {
    private(set) var frameCount: Int64 = 0
    private var sumOfSquares: Double = 0
    private var sampleCount: Int64 = 0
    private var peak: Float = 0

    mutating func add(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let frames = vDSP_Length(buffer.frameLength)
        for channel in 0..<Int(buffer.format.channelCount) {
            var squares: Float = 0
            vDSP_svesq(channels[channel], 1, &squares, frames)
            var magnitude: Float = 0
            vDSP_maxmgv(channels[channel], 1, &magnitude, frames)
            sumOfSquares += Double(squares)
            peak = max(peak, magnitude)
        }
        sampleCount += Int64(buffer.frameLength) * Int64(buffer.format.channelCount)
        frameCount += Int64(buffer.frameLength)
    }

    /// Returns the level since the last flush and starts a new window.
    mutating func flush(time: TimeInterval) -> AudioLevel {
        let rms = sampleCount > 0 ? Float((sumOfSquares / Double(sampleCount)).squareRoot()) : 0
        let level = AudioLevel(rms: min(rms, 1), peak: min(peak, 1), time: time)
        self = LevelMeter()
        return level
    }
}
