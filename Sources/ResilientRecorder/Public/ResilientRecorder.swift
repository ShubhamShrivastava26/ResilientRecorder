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
    /// Set while `start`, `pause` or `stop` is suspended, so overlapping calls are rejected
    /// instead of interleaving.
    private var isTransitioning = false

    public init(configuration: RecorderConfiguration = RecorderConfiguration()) {
        self.init(configuration: configuration, environment: .live())
    }

    init(configuration: RecorderConfiguration, environment: RecorderEnvironment) {
        self.configuration = configuration
        self.environment = environment
        self.manifestStore = ManifestStore(fileSystem: environment.fileSystem)
    }

    deinit {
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
    @discardableResult
    public func start() async throws -> RecordingSession.ID {
        guard state == .idle, !isTransitioning else { throw RecorderError.alreadyRecording }
        try configuration.validate()
        isTransitioning = true
        defer { isTransitioning = false }

        guard await environment.permission.request() else {
            throw RecorderError.microphonePermissionDenied
        }

        let layout = try StorageLayout.resolve(configuration.storageDirectory)
        let id = RecordingSession.ID()
        let directory = layout.directory(for: id)
        let fileSystem = environment.fileSystem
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
        if configuration.managesAudioSession {
            try environment.audioSession.activate()
        }
        try beginCapture()
        state = .recording
        eventHub.yield(.resumed)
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
            writerFactory: environment.writerFactory,
            fileSystem: environment.fileSystem,
            output: ChunkPipeline.Output(
                chunkClosed: { continuation.yield(.chunkClosed($0)) },
                level: { levelHub.yield($0) },
                failure: { continuation.yield(.failure($0)) }
            )
        )

        // One consumer handles pipeline events in order, on the actor.
        let consumer = Task { [weak self] in
            for await event in pipelineEvents {
                await self?.handle(event)
            }
        }

        do {
            try capture.start { buffer in
                pipeline.process(buffer)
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

    private func handle(_ event: PipelineEvent) {
        switch event {
        case .chunkClosed(let chunk):
            record(chunk)
        case .failure(let error):
            eventHub.yield(.error(error))
            // Stop outside this handler: stopping waits for the event consumer to drain, and
            // this handler runs inside it.
            Task { [weak self] in
                _ = try? await self?.stop()
            }
        }
    }

    /// Adds a closed chunk to the manifest, saves it and announces it.
    private func record(_ closed: ClosedChunk) {
        guard var recording = active else { return }
        let record = ChunkRecord(
            index: closed.index,
            fileName: closed.fileName,
            duration: closed.duration,
            byteCount: closed.byteCount,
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
