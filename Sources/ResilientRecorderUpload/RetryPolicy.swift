import Foundation

/// How long ``UploadQueue`` waits before retrying a failed upload.
///
/// The wait after the n-th failure is `baseDelay × multiplier^(n-1)`, capped at
/// `maximumDelay`, then spread by up to ±`jitter` so many devices don't retry in lockstep.
public struct RetryPolicy: Sendable, Equatable {
    public var baseDelay: Duration
    public var maximumDelay: Duration
    public var multiplier: Double
    /// Fraction of the delay to randomize, from 0 (none) to 1.
    public var jitter: Double
    /// Failures after which a chunk is dropped, or `nil` to keep trying. Failures while the
    /// device is offline don't count.
    public var maximumAttempts: Int?

    public init(
        baseDelay: Duration = .seconds(2),
        maximumDelay: Duration = .seconds(300),
        multiplier: Double = 2,
        jitter: Double = 0.2,
        maximumAttempts: Int? = nil
    ) {
        self.baseDelay = baseDelay
        self.maximumDelay = maximumDelay
        self.multiplier = max(1, multiplier)
        self.jitter = min(max(jitter, 0), 1)
        self.maximumAttempts = maximumAttempts
    }

    /// Exponential backoff: 2 s, 4 s, 8 s and so on, up to 5 minutes by default.
    public static func exponential(
        base: Duration = .seconds(2),
        max: Duration = .seconds(300),
        multiplier: Double = 2,
        jitter: Double = 0.2,
        maximumAttempts: Int? = nil
    ) -> RetryPolicy {
        RetryPolicy(baseDelay: base, maximumDelay: max, multiplier: multiplier, jitter: jitter, maximumAttempts: maximumAttempts)
    }

    /// The wait after `failures` failures. `random` is a value in 0...1.
    func delay(afterFailures failures: Int, random: Double) -> Duration {
        // Work in seconds as Double: growth overflows to infinity after enough failures, and
        // multiplying a Duration by infinity traps.
        let exponent = Double(Swift.max(failures - 1, 0))
        let uncapped = Self.seconds(baseDelay) * pow(multiplier, exponent)
        let cap = Self.seconds(maximumDelay)
        let capped = uncapped.isFinite && uncapped < cap ? uncapped : cap
        let spread = 1 + jitter * (2 * min(max(random, 0), 1) - 1)
        return .seconds(capped * spread)
    }

    private static func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
