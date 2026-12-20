@preconcurrency import AVFoundation

/// Records audio to disk in short chunks, so a crash or kill loses at most the chunk in
/// progress.
///
/// ```swift
/// let recorder = ResilientRecorder(configuration: .init(chunkDuration: 15))
///
/// Task {
///     for await event in recorder.events {
///         if case .chunkSaved(let chunk) = event { print("Saved", chunk.fileURL) }
///     }
/// }
///
/// try await recorder.start()
/// // ...
/// let session = try await recorder.stop()
/// ```
///
/// One recorder records one session at a time and can be reused for later sessions.
public actor ResilientRecorder {
    /// The settings this recorder was created with.
    public nonisolated let configuration: RecorderConfiguration

    /// What the recorder is doing right now.
    public private(set) var state: RecorderState = .idle

    private let environment: RecorderEnvironment
    private let manifestStore: ManifestStore
    private let eventHub = Broadcaster<RecorderEvent>(bufferingPolicy: .unbounded)
    private let levelHub = Broadcaster<AudioLevel>(bufferingPolicy: .bufferingNewest(1))

    private var active: ActiveRecording?
    /// Set while `start`, `pause`, `stop` or an interruption is suspended, so overlapping
    /// calls are rejected instead of interleaving.
    private var isTransitioning = false
    /// Watches the audio session for interruptions and route changes while a session is open.
    private var sessionObserver: Task<Void, Never>?
    /// Bumped each time capture starts, so a hardware-change callback from an old capture is
    /// ignored.
    private var captureGeneration = 0
    /// Set once a limit, a failure or low disk space has asked the session to stop, so the
    /// request isn't repeated for chunks saved in the meantime.
    private var stopRequested = false

    public init(configuration: RecorderConfiguration = RecorderConfiguration()) {
        self.init(configuration: configuration, environment: .live())
    }

    init(configuration: RecorderConfiguration, environment: RecorderEnvironment) {
        self.configuration = configuration
        self.environment = environment
        self.manifestStore = ManifestStore(fileSystem: environment.fileSystem)
    }

    deinit {
        sessionObserver?.cancel()
        eventHub.finish()
        levelHub.finish()
    }

    // MARK: - Streams

    /// Recorder events. Each access returns a new stream, so several listeners can observe the
    /// same recorder. Events are never dropped.
    public nonisolated var events: AsyncStream<RecorderEvent> {
        eventHub.stream()
    }

    /// Input levels, about every ``RecorderConfiguration/levelUpdateInterval`` seconds while
    /// recording. Each access returns a new stream that keeps only the newest value, so a slow
    /// or hidden view never builds up a backlog.
    public nonisolated var levels: AsyncStream<AudioLevel> {
        levelHub.stream()
    }

    // MARK: - Recording

    /// Starts a new session and returns its ID.
    ///
    /// Asks for microphone access first if the user hasn't decided yet.
    ///
    /// - Parameter metadata: Values saved with the session, such as a title, tags or a user
    ///   ID for uploads. They come back in ``RecordingSession/metadata``, also after recovery.
    @discardableResult
    public func start(metadata: [String: String] = [:]) async throws -> RecordingSession.ID {
        guard state == .idle, !isTransitioning else { throw RecorderError.alreadyRecording }
        try configuration.validate()
        isTransitioning = true
        defer { isTransitioning = false }
        stopRequested = false

        guard await environment.permission.request() else {
            throw RecorderError.microphonePermissionDenied
        }

        let layout = try StorageLayout.resolve(configuration.storageDirectory)
        let id = RecordingSession.ID()
        let directory = layout.directory(for: id)
        let fileSystem = environment.fileSystem
        do {
            try fileSystem.createDirectory(at: layout.sessionsDirectory)
        } catch {
            throw RecorderError.storageUnavailable(error.localizedDescription)
        }
        guard hasEnoughDiskSpace(at: layout.sessionsDirectory) else {
            throw RecorderError.insufficientDiskSpace
        }
        do {
            try fileSystem.createDirectory(at: directory)
        } catch {
            throw RecorderError.storageUnavailable(error.localizedDescription)
        }
        try? fileSystem.setProtection(configuration.fileProtection, at: directory)

        let now = environment.now()
        let manifest = SessionManifest(
            id: id,
            createdAt: now,
            updatedAt: now,
            status: .recording,
            format: configuration.audioFormat,
            chunkDuration: configuration.chunkDuration,
            metadata: metadata,
            chunks: []
        )

        do {
            try writeManifest(manifest, in: directory)
            if configuration.managesAudioSession {
                try environment.audioSession.activate()
            }
            active = ActiveRecording(manifest: manifest, directory: directory)
            environment.registry.register(id)
            try beginCapture()
        } catch {
            active = nil
            environment.registry.unregister(id)
            if configuration.managesAudioSession { environment.audioSession.deactivate() }
            try? fileSystem.removeItem(at: directory)
            throw RecorderError.wrap(error, as: RecorderError.engineFailed)
        }

        state = .recording
        startObservingAudioSession()
        eventHub.yield(.started(id))
        return id
    }

    /// Saves the chunk in progress and stops capturing. ``resume()`` continues the same
    /// session in a new chunk.
    public func pause() async throws {
        guard state == .recording, !isTransitioning else { throw RecorderError.notRecording }
        isTransitioning = true
        defer { isTransitioning = false }

        await endCapture()
        state = .paused
    }

    /// Continues a paused or interrupted session in a new chunk.
    public func resume() async throws {
        guard state == .paused || state == .interrupted, !isTransitioning else {
            throw RecorderError.notPaused
        }
        try resumeCapture()
    }

    /// Saves the chunk in progress, marks the session finished and returns it.
    public func stop() async throws -> RecordingSession {
        guard state != .idle, active != nil, !isTransitioning else { throw RecorderError.notRecording }
        isTransitioning = true
        defer { isTransitioning = false }

        await endCapture()
        guard var recording = active else { throw RecorderError.notRecording }

        recording.manifest.status = .finished
        recording.manifest.updatedAt = environment.now()
        do {
            try writeManifest(recording.manifest, in: recording.directory)
        } catch {
            // The chunks are safe on disk; recovery will offer this session on the next launch.
            eventHub.yield(.error(RecorderError.wrap(error, as: RecorderError.manifestWriteFailed)))
        }

        active = nil
        sessionObserver?.cancel()
        sessionObserver = nil
        environment.registry.unregister(recording.manifest.id)
        if configuration.managesAudioSession { environment.audioSession.deactivate() }
        state = .idle

        let session = recording.manifest.session(in: recording.directory)
        eventHub.yield(.stopped(session))
        return session
    }

    // MARK: - Capture

    /// Creates a pipeline for the active session and starts feeding it audio.
    private func beginCapture() throws {
        guard var recording = active else { throw RecorderError.notRecording }

        let capture = environment.makeCapture()
        let input = try capture.inputFormat()

        // A session keeps one sample rate for all its chunks, even if the input changes.
        let sampleRate = recording.manifest.format.sampleRate ?? input.sampleRate
        if recording.manifest.format.sampleRate == nil {
            recording.manifest.format.sampleRate = sampleRate
            try writeManifest(recording.manifest, in: recording.directory)
        }
        guard let processingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(recording.manifest.format.channelCount),
            interleaved: false
        ) else {
            throw RecorderError.invalidConfiguration("Unsupported audio format.")
        }

        let (pipelineEvents, continuation) = AsyncStream.makeStream(of: PipelineEvent.self)
        let levelHub = self.levelHub
        let pipeline = ChunkPipeline(
            directory: recording.directory,
            processingFormat: processingFormat,
            bitRate: recording.manifest.format.bitRate,
            chunkDuration: configuration.chunkDuration,
            levelInterval: configuration.levelUpdateInterval,
            firstChunkIndex: recording.manifest.nextChunkIndex,
            startOffset: recording.manifest.duration,
            maximumDuration: configuration.maximumDuration,
            writerFactory: environment.writerFactory,
            fileSystem: environment.fileSystem,
            output: ChunkPipeline.Output(
                chunkClosed: { continuation.yield(.chunkClosed($0)) },
                level: { levelHub.yield($0) },
                failure: { continuation.yield(.failure($0)) },
                durationLimitReached: { continuation.yield(.limitReached(.duration)) }
            )
        )

        // One consumer handles pipeline events in order, on the actor.
        let consumer = Task { [weak self] in
            for await event in pipelineEvents {
                await self?.handle(event)
            }
        }

        captureGeneration += 1
        let generation = captureGeneration
        do {
            try capture.start { buffer in
                pipeline.process(buffer)
            } onConfigurationChange: { [weak self] in
                Task { await self?.handleConfigurationChange(generation: generation) }
            }
        } catch {
            continuation.finish()
            consumer.cancel()
            throw error
        }

        recording.capture = capture
        recording.pipeline = pipeline
        recording.pipelineEvents = continuation
        recording.consumer = consumer
        active = recording
    }

    /// Stops capture, closes the chunk in progress and waits until every chunk is in the
    /// manifest.
    private func endCapture() async {
        guard var recording = active, let capture = recording.capture, let pipeline = recording.pipeline else {
            return
        }
        capture.stop()

        let lastChunk: ClosedChunk?
        do {
            lastChunk = try pipeline.finish()
        } catch {
            lastChunk = nil
            eventHub.yield(.error(RecorderError.wrap(error, as: RecorderError.writeFailed)))
        }

        recording.pipelineEvents?.finish()
        let consumer = recording.consumer
        recording.capture = nil
        recording.pipeline = nil
        recording.pipelineEvents = nil
        recording.consumer = nil
        active = recording

        // Chunks the pipeline closed earlier are recorded first, so indices stay in order.
        await consumer?.value
        if let lastChunk {
            record(lastChunk)
        }
    }

    private func resumeCapture() throws {
        if configuration.managesAudioSession {
            try environment.audioSession.activate()
        }
        try beginCapture()
        state = .recording
        eventHub.yield(.resumed)
    }

    // MARK: - Interruptions

    private func startObservingAudioSession() {
        sessionObserver?.cancel()
        let events = environment.audioSession.events
        sessionObserver = Task { [weak self] in
            for await event in events {
                await self?.handleAudioSessionEvent(event)
            }
        }
    }

    private func handleAudioSessionEvent(_ event: AudioSessionEvent) async {
        guard active != nil, !isTransitioning else { return }
        switch event {
        case .interruptionBegan:
            // iOS has already stopped the engine. Save what was recorded so far.
            guard state == .recording else { return }
            await interrupt(.audioSessionInterrupted)

        case .interruptionEnded(let shouldResume):
            guard state == .interrupted, shouldResume, configuration.resumesAfterInterruption else { return }
            resumeAfterInterruption()

        case .routeChanged(let change):
            // The engine reports the hardware change separately and capture restarts there.
            eventHub.yield(.routeChanged(change))

        case .mediaServicesReset:
            // Every audio object is now invalid. Save what we can, then rebuild with a new
            // engine.
            if state == .recording {
                await interrupt(.mediaServicesReset)
            } else {
                eventHub.yield(.interrupted(.mediaServicesReset))
            }
            if state == .interrupted, configuration.resumesAfterInterruption {
                resumeAfterInterruption()
            }
        }
    }

    private func interrupt(_ reason: InterruptionReason) async {
        isTransitioning = true
        defer { isTransitioning = false }
        await endCapture()
        state = .interrupted
        eventHub.yield(.interrupted(reason))
    }

    private func resumeAfterInterruption() {
        do {
            try resumeCapture()
        } catch {
            // Stay interrupted; the app can call resume() later.
            eventHub.yield(.error(RecorderError.wrap(error, as: RecorderError.engineFailed)))
        }
    }

    /// The audio hardware changed, for example AirPods connected or the default input device
    /// changed. The engine has stopped, and the input format may be different, so the chunk in
    /// progress is closed and capture restarts in a new chunk.
    private func handleConfigurationChange(generation: Int) async {
        guard generation == captureGeneration, state == .recording, !isTransitioning else { return }
        isTransitioning = true
        defer { isTransitioning = false }

        await endCapture()
        do {
            try beginCapture()
            #if os(macOS)
            // On iOS the audio session already reported the route change.
            eventHub.yield(.routeChanged(.configurationChanged))
            #endif
        } catch {
            // No usable input right now, for example the only microphone was unplugged.
            state = .interrupted
            eventHub.yield(.error(RecorderError.wrap(error, as: RecorderError.engineFailed)))
        }
    }

    private func handle(_ event: PipelineEvent) {
        switch event {
        case .chunkClosed(let chunk):
            record(chunk)
        case .failure(let error):
            eventHub.yield(.error(error))
            stopSoon()
        case .limitReached(let limit):
            guard !stopRequested else { return }
            eventHub.yield(.limitReached(limit))
            stopSoon()
        }
    }

    /// Stops outside the current handler: stopping waits for the pipeline event consumer to
    /// drain, and pipeline events are handled inside it.
    private func stopSoon() {
        guard !stopRequested else { return }
        stopRequested = true
        Task { [weak self] in
            _ = try? await self?.stop()
        }
    }

    private func hasEnoughDiskSpace(at url: URL) -> Bool {
        guard let minimum = configuration.minimumFreeDiskSpace,
              let available = environment.fileSystem.availableCapacity(at: url)
        else { return true }
        return available >= minimum
    }

    /// Adds a closed chunk to the manifest, saves it and announces it, then checks the
    /// session's size limit and free disk space.
    private func record(_ closed: ClosedChunk) {
        guard var recording = active else { return }
        let fileURL = recording.directory.appending(path: closed.fileName)
        let sha256: String
        do {
            sha256 = try Checksum.sha256(of: fileURL, fileSystem: environment.fileSystem)
        } catch {
            eventHub.yield(.error(.writeFailed("Couldn't read back \(closed.fileName): \(error.localizedDescription)")))
            return
        }
        let record = ChunkRecord(
            index: closed.index,
            fileName: closed.fileName,
            duration: closed.duration,
            byteCount: closed.byteCount,
            sha256: sha256,
            createdAt: environment.now()
        )
        let startOffset = recording.manifest.duration
        recording.manifest.chunks.append(record)
        recording.manifest.updatedAt = record.createdAt
        active = recording

        try? environment.fileSystem.setProtection(
            configuration.fileProtection,
            at: recording.directory.appending(path: closed.fileName)
        )
        do {
            try writeManifest(recording.manifest, in: recording.directory)
        } catch {
            // The chunk file is complete on disk; recovery adds it back if the app crashes.
            eventHub.yield(.error(RecorderError.wrap(error, as: RecorderError.manifestWriteFailed)))
        }
        let chunk = record.chunk(
            sessionID: recording.manifest.id,
            directory: recording.directory,
            startOffset: startOffset
        )
        eventHub.yield(.chunkSaved(chunk))

        // Only while capturing: the last chunk of a pause or stop needs no further checks.
        guard recording.capture != nil else { return }
        guard !stopRequested else { return }
        if let maximumSize = configuration.maximumSize, recording.manifest.byteCount >= maximumSize {
            eventHub.yield(.limitReached(.size))
            stopSoon()
        } else if !hasEnoughDiskSpace(at: recording.directory) {
            eventHub.yield(.error(.insufficientDiskSpace))
            stopSoon()
        }
    }

    private func writeManifest(_ manifest: SessionManifest, in directory: URL) throws {
        try manifestStore.write(manifest, in: directory)
        try? environment.fileSystem.setProtection(
            configuration.fileProtection,
            at: directory.appending(path: StorageLayout.manifestFileName)
        )
    }
}

private enum PipelineEvent: Sendable {
    case chunkClosed(ClosedChunk)
    case failure(RecorderError)
    case limitReached(RecordingLimit)
}

/// The session being recorded, and the capture feeding it while not paused.
private struct ActiveRecording {
    var manifest: SessionManifest
    let directory: URL
    var capture: (any AudioCapturing)?
    var pipeline: ChunkPipeline?
    var pipelineEvents: AsyncStream<PipelineEvent>.Continuation?
    var consumer: Task<Void, Never>?
}
