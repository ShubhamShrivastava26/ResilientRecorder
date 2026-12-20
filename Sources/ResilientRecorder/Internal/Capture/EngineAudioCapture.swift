@preconcurrency import AVFoundation

/// Captures microphone input with an `AVAudioEngine` tap.
final class EngineAudioCapture: AudioCapturing, @unchecked Sendable {
    static let bufferSize: AVAudioFrameCount = 4096

    // Everything below is only touched with `lock` held.
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private var isRunning = false
    private var configurationObserver: (any NSObjectProtocol)?

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    func inputFormat() throws -> AVAudioFormat {
        try lock.withLock { try validInputFormat() }
    }

    func start(
        _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onConfigurationChange: @escaping @Sendable () -> Void
    ) throws {
        try lock.withLock {
            guard !isRunning else { return }
            let format = try validInputFormat()
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: Self.bufferSize, format: format) { buffer, _ in
                handler(buffer)
            }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                throw RecorderError.engineFailed(error.localizedDescription)
            }
            isRunning = true

            // The engine stops itself when the hardware changes; the recorder restarts it.
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { _ in
                onConfigurationChange()
            }
        }
    }

    func stop() {
        lock.withLock {
            if let configurationObserver {
                NotificationCenter.default.removeObserver(configurationObserver)
                self.configurationObserver = nil
            }
            guard isRunning else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            isRunning = false
        }
    }

    private func validInputFormat() throws -> AVAudioFormat {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecorderError.noInputDevice
        }
        return format
    }
}
