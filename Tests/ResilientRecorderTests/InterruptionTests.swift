import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Interruptions and route changes")
struct InterruptionTests {
    /// Starts recording and waits until the recorder is listening to the audio session.
    func startRecording(_ harness: RecorderHarness) async throws -> RecordingSession.ID {
        let id = try await harness.recorder.start()
        try await eventually("listening to the audio session") { harness.audioSession.listenerCount > 0 }
        return id
    }

    @Test("A phone call saves the chunk in progress, then recording continues in a new chunk")
    func interruptionSavesTheChunkAndResumes() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)
        let id = try await startRecording(harness)
        harness.capture.emit(seconds: 1.5)

        harness.audioSession.send(.interruptionBegan)
        try await eventually("interrupted") { await harness.recorder.state == .interrupted }
        #expect(!harness.capture.isRunning)
        #expect(try harness.manifest(id).chunks.map(\.duration) == [1, 0.5])

        harness.audioSession.send(.interruptionEnded(shouldResume: true))
        try await eventually("recording again") { await harness.recorder.state == .recording }
        harness.capture.emit(seconds: 1)
        let session = try await harness.recorder.stop()

        #expect(session.chunks.map(\.index) == [1, 2, 3])
        #expect(session.chunks.map(\.startOffset) == [0, 1, 1.5])
        try await eventually("events") { events.stoppedSessions.count == 1 }
        #expect(events.elements.contains(.interrupted(.audioSessionInterrupted)))
        #expect(events.elements.contains(.resumed))
    }

    @Test func staysInterruptedWhenTheSystemSaysNotToResume() async throws {
        let harness = RecorderHarness()
        _ = try await startRecording(harness)

        harness.audioSession.send(.interruptionBegan)
        try await eventually("interrupted") { await harness.recorder.state == .interrupted }
        harness.audioSession.send(.interruptionEnded(shouldResume: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await harness.recorder.state == .interrupted)

        try await harness.recorder.resume()
        #expect(await harness.recorder.state == .recording)
        _ = try await harness.recorder.stop()
    }

    @Test func staysInterruptedWhenAutomaticResumeIsOff() async throws {
        let harness = RecorderHarness(resumesAfterInterruption: false)
        _ = try await startRecording(harness)

        harness.audioSession.send(.interruptionBegan)
        try await eventually("interrupted") { await harness.recorder.state == .interrupted }
        harness.audioSession.send(.interruptionEnded(shouldResume: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await harness.recorder.state == .interrupted)
        _ = try await harness.recorder.stop()
    }

    @Test func stoppingWhileInterruptedFinishesTheSession() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        _ = try await startRecording(harness)
        harness.capture.emit(seconds: 1.2)
        harness.audioSession.send(.interruptionBegan)
        try await eventually("interrupted") { await harness.recorder.state == .interrupted }

        let session = try await harness.recorder.stop()
        #expect(session.status == .finished)
        #expect(session.chunks.count == 2)
    }

    @Test func reportsRouteChanges() async throws {
        let harness = RecorderHarness()
        let events = StreamLog(harness.recorder.events)
        _ = try await startRecording(harness)

        harness.audioSession.send(.routeChanged(.oldDeviceUnavailable))
        try await eventually("route change event") { events.elements.contains(.routeChanged(.oldDeviceUnavailable)) }
        #expect(await harness.recorder.state == .recording)
        _ = try await harness.recorder.stop()
    }

    @Test("A hardware change, like AirPods connecting, restarts capture in a new chunk")
    func hardwareChangeRestartsCapture() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let id = try await startRecording(harness)
        harness.capture.emit(seconds: 0.5)

        harness.capture.simulateConfigurationChange()
        try await eventually("capture restarted") { harness.capture.startCount == 2 && harness.capture.isRunning }
        #expect(try harness.manifest(id).chunks.map(\.duration) == [0.5])

        harness.capture.emit(seconds: 1)
        let session = try await harness.recorder.stop()
        #expect(session.chunks.map(\.duration) == [0.5, 1])
        #expect(session.chunks.map(\.index) == [1, 2])
    }

    @Test func losingTheOnlyInputLeavesTheRecorderInterrupted() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)
        let id = try await startRecording(harness)
        harness.capture.emit(seconds: 0.5)

        harness.capture.startError = .noInputDevice
        harness.capture.simulateConfigurationChange()
        try await eventually("interrupted") { await harness.recorder.state == .interrupted }
        try await eventually("error event") { events.errors.contains(.noInputDevice) }
        #expect(try harness.manifest(id).chunks.count == 1)

        harness.capture.startError = nil
        try await harness.recorder.resume()
        harness.capture.emit(seconds: 0.5)
        let session = try await harness.recorder.stop()
        #expect(session.chunks.map(\.index) == [1, 2])
    }

    @Test func rebuildsCaptureAfterAMediaServicesReset() async throws {
        let harness = RecorderHarness(chunkDuration: 1)
        let events = StreamLog(harness.recorder.events)
        _ = try await startRecording(harness)
        harness.capture.emit(seconds: 0.3)

        harness.audioSession.send(.mediaServicesReset)
        try await eventually("rebuilt") { harness.capture.startCount == 2 }
        try await eventually("events") {
            events.elements.contains(.interrupted(.mediaServicesReset)) && events.elements.contains(.resumed)
        }
        #expect(await harness.recorder.state == .recording)
        let session = try await harness.recorder.stop()
        #expect(session.chunks.count == 1)
    }

    @Test func ignoresSessionEventsAfterStopping() async throws {
        let harness = RecorderHarness()
        _ = try await startRecording(harness)
        _ = try await harness.recorder.stop()
        try await eventually("stopped listening") { harness.audioSession.listenerCount == 0 }

        harness.audioSession.send(.interruptionBegan)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.recorder.state == .idle)
    }
}
