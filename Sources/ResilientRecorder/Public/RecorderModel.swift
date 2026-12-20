import Foundation
import Observation

/// An observable view of a ``ResilientRecorder`` for SwiftUI.
///
/// ```swift
/// struct RecordView: View {
///     @State private var model = RecorderModel(recorder: ResilientRecorder())
///
///     var body: some View {
///         VStack {
///             Text(Duration.seconds(model.elapsed).formatted(.time(pattern: .minuteSecond)))
///             ProgressView(value: Double(model.level?.normalized ?? 0))
///             Button(model.state == .idle ? "Record" : "Stop") {
///                 Task {
///                     if model.state == .idle { await model.start() } else { await model.stop() }
///                 }
///             }
///         }
///     }
/// }
/// ```
///
/// Errors are caught and published in ``lastError`` rather than thrown, so a view can show
/// them without a `do`/`catch`.
@MainActor
@Observable
public final class RecorderModel {
    /// The recorder this model drives and observes.
    public let recorder: ResilientRecorder

    /// What the recorder is doing.
    public private(set) var state: RecorderState = .idle
    /// Seconds recorded in the current session, updated with each level reading.
    public private(set) var elapsed: TimeInterval = 0
    /// The latest input level, or `nil` when not recording.
    public private(set) var level: AudioLevel?
    /// Chunks saved in the current session, in order.
    public private(set) var chunks: [Chunk] = []
    /// The most recent error, from a call or from the recorder's events.
    public private(set) var lastError: RecorderError?

    @ObservationIgnored
    private nonisolated(unsafe) var observers: [Task<Void, Never>] = []

    public init(recorder: ResilientRecorder) {
        self.recorder = recorder
        let events = recorder.events
        let levels = recorder.levels
        observers = [
            Task { [weak self] in
                for await event in events {
                    self?.apply(event)
                }
            },
            Task { [weak self] in
                for await level in levels {
                    self?.apply(level)
                }
            },
        ]
    }

    deinit {
        observers.forEach { $0.cancel() }
    }

    /// Starts a new session. See ``ResilientRecorder/start(metadata:)``.
    public func start(metadata: [String: String] = [:]) async {
        lastError = nil
        chunks = []
        elapsed = 0
        await perform { try await $0.start(metadata: metadata) }
    }

    /// Saves the chunk in progress and pauses.
    public func pause() async {
        await perform { try await $0.pause() }
    }

    /// Continues a paused or interrupted session.
    public func resume() async {
        await perform { try await $0.resume() }
    }

    /// Stops the session and returns it, or `nil` if stopping failed.
    @discardableResult
    public func stop() async -> RecordingSession? {
        var session: RecordingSession?
        await perform { session = try await $0.stop() }
        level = nil
        return session
    }

    private func perform(_ action: (ResilientRecorder) async throws -> Void) async {
        do {
            try await action(recorder)
        } catch {
            lastError = RecorderError.wrap(error, as: RecorderError.engineFailed)
        }
        state = await recorder.state
    }

    private func apply(_ event: RecorderEvent) {
        switch event {
        case .started:
            state = .recording
        case .chunkSaved(let chunk):
            chunks.append(chunk)
            elapsed = max(elapsed, chunk.startOffset + chunk.duration)
        case .interrupted:
            state = .interrupted
            level = nil
        case .resumed:
            state = .recording
        case .stopped(let session):
            state = .idle
            level = nil
            elapsed = session.duration
        case .error(let error):
            lastError = error
            refreshState()
        case .routeChanged, .limitReached:
            break
        }
    }

    private func apply(_ level: AudioLevel) {
        guard state == .recording else { return }
        self.level = level
        elapsed = max(elapsed, level.time)
    }

    /// Some errors change the state without another event, for example losing the only input.
    private func refreshState() {
        Task { [weak self] in
            guard let self else { return }
            self.state = await self.recorder.state
        }
    }
}
