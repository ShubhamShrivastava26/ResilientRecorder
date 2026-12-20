import Foundation
import Observation
import ResilientRecorder
import ResilientRecorderUpload

/// Everything the example screens show: the recorder, recovery, uploads and an event log.
@MainActor
@Observable
final class ExampleModel {
    let recorder: RecorderModel
    private(set) var incompleteSessions: [RecordingSession] = []
    private(set) var lastSession: RecordingSession?
    private(set) var log: [LogEntry] = []
    private(set) var exportProgress: Double?
    private(set) var exportedFile: URL?
    private(set) var uploadsEnabled = false
    private(set) var simulatesFlakyNetwork = true

    @ObservationIgnored private let recovery = RecoveryManager()
    @ObservationIgnored private let uploader: SimulatedUploader
    @ObservationIgnored private let uploadQueue: UploadQueue
    @ObservationIgnored private var uploadsAttached = false

    struct LogEntry: Identifiable {
        let id = UUID()
        let date = Date()
        let text: String
    }

    init() {
        let recorder = ResilientRecorder(configuration: .init(chunkDuration: 10, maximumDuration: 60 * 60))
        let uploader = SimulatedUploader()
        self.recorder = RecorderModel(recorder: recorder)
        self.uploader = uploader
        self.uploadQueue = UploadQueue(uploader: uploader, policy: .exponential(base: .seconds(1), max: .seconds(20)))

        let events = recorder.events
        Task { [weak self] in
            for await event in events { self?.note(event) }
        }
        let uploadEvents = uploadQueue.events
        Task { [weak self] in
            for await event in uploadEvents { self?.note(event) }
        }
    }

    // MARK: - Lifecycle

    func onLaunch() async {
        await refreshIncompleteSessions()
        try? await uploadQueue.resumePending()
    }

    func refreshIncompleteSessions() async {
        do {
            incompleteSessions = try await recovery.incompleteSessions()
            if !incompleteSessions.isEmpty {
                append("Found \(incompleteSessions.count) unfinished session(s) from the last run.")
            }
        } catch {
            append("Recovery failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Recording

    func toggleRecording() async {
        switch recorder.state {
        case .idle:
            exportedFile = nil
            await recorder.start(metadata: ["title": "Recording \(Date().formatted(date: .omitted, time: .shortened))"])
        case .recording, .paused, .interrupted:
            lastSession = await recorder.stop()
        }
    }

    func togglePause() async {
        if recorder.state == .recording {
            await recorder.pause()
        } else {
            await recorder.resume()
        }
    }

    /// Ends the process mid-recording, the way a crash or the system killing the app would.
    /// Relaunch the app to see the session offered for recovery.
    func simulateCrash() -> Never {
        exit(0)
    }

    // MARK: - Recovery

    func recover(_ session: RecordingSession) async {
        do {
            let recovered = try await recovery.recover(session)
            lastSession = recovered
            append("Recovered \(recovered.chunks.count) chunk(s), \(Self.format(recovered.duration)).")
            if uploadsEnabled {
                for chunk in recovered.chunks { try await uploadQueue.enqueue(chunk) }
            }
        } catch {
            append("Recover failed: \(error.localizedDescription)")
        }
        await refreshIncompleteSessions()
    }

    func discard(_ session: RecordingSession) async {
        do {
            try await recovery.discard(session)
            append("Discarded an unfinished session.")
        } catch {
            append("Discard failed: \(error.localizedDescription)")
        }
        await refreshIncompleteSessions()
    }

    // MARK: - Export

    func exportLastSession() async {
        guard let session = lastSession else { return }
        let destination = FileManager.default.temporaryDirectory.appending(path: "\(session.id).m4a")
        exportProgress = 0
        do {
            let url = try await SessionExporter().export(session, to: destination) { value in
                Task { @MainActor [weak self] in self?.exportProgress = value }
            }
            exportedFile = url
            append("Exported \(Self.format(session.duration)) to one file.")
        } catch {
            append("Export failed: \(error.localizedDescription)")
        }
        exportProgress = nil
    }

    // MARK: - Uploads

    func setUploadsEnabled(_ enabled: Bool) {
        uploadsEnabled = enabled
        if enabled { Task { await attachUploads() } }
    }

    func setSimulatesFlakyNetwork(_ flaky: Bool) {
        simulatesFlakyNetwork = flaky
        uploader.failureRate = flaky ? 0.3 : 0
    }

    private func attachUploads() async {
        guard !uploadsAttached else { return }
        uploadsAttached = true
        await uploadQueue.attach(to: recorder.recorder)
        append("Uploading chunks as they're saved.")
    }

    // MARK: - Log

    private func note(_ event: RecorderEvent) {
        switch event {
        case .started: append("Started recording.")
        case .chunkSaved(let chunk): append("Saved chunk \(chunk.index) (\(Self.format(chunk.duration)), \(chunk.byteCount / 1024) KB).")
        case .interrupted(let reason): append("Interrupted: \(reason).")
        case .resumed: append("Resumed in a new chunk.")
        case .routeChanged(let change): append("Audio route changed: \(change).")
        case .limitReached(let limit): append("Reached the \(limit) limit.")
        case .stopped(let session): append("Stopped. \(session.chunks.count) chunk(s), \(Self.format(session.duration)).")
        case .error(let error): append("Error: \(error.localizedDescription)")
        }
    }

    private func note(_ event: UploadEvent) {
        switch event {
        case .uploaded(let id): append("Uploaded chunk \(id.index).")
        case .retrying(let id, let attempt, let delay): append("Upload of chunk \(id.index) failed (attempt \(attempt)), retrying in \(delay.formatted()).")
        case .failed(let id, let reason): append("Gave up on chunk \(id.index): \(reason)")
        case .waitingForNetwork: append("Waiting for the network.")
        }
    }

    private func append(_ text: String) {
        log.insert(LogEntry(text: text), at: 0)
        if log.count > 200 { log.removeLast() }
    }

    static func format(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}
