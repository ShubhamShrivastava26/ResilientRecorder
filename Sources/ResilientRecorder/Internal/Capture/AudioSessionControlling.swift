@preconcurrency import AVFoundation

/// Something the system did to the audio session.
enum AudioSessionEvent: Sendable, Equatable {
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    case routeChanged(RouteChange)
    case mediaServicesReset
}

/// Sets up and tears down the platform audio session around a recording, and reports
/// interruptions and route changes.
protocol AudioSessionControlling: Sendable {
    func activate() throws
    func deactivate()
    /// A new stream of session events on each access.
    var events: AsyncStream<AudioSessionEvent> { get }
}

#if os(iOS)
/// Configures the shared `AVAudioSession` for recording and turns its notifications into
/// ``AudioSessionEvent``s.
///
/// `.playAndRecord` with `.allowBluetooth` lets AirPods and other headsets act as the
/// microphone, and `.defaultToSpeaker` keeps any playback on the speaker rather than the
/// receiver.
final class SystemAudioSession: AudioSessionControlling, @unchecked Sendable {
    private let hub = Broadcaster<AudioSessionEvent>(bufferingPolicy: .unbounded)
    // Written once in init, read in deinit.
    private var observers: [any NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let hub = self.hub

        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { notification in
            if let event = Self.interruptionEvent(from: notification.userInfo) {
                hub.yield(event)
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { notification in
            if let change = Self.routeChange(from: notification.userInfo) {
                hub.yield(.routeChanged(change))
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { _ in
            hub.yield(.mediaServicesReset)
        })
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        hub.finish()
    }

    var events: AsyncStream<AudioSessionEvent> { hub.stream() }

    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetooth, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            throw RecorderError.audioSessionFailed(error.localizedDescription)
        }
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static func interruptionEvent(from userInfo: [AnyHashable: Any]?) -> AudioSessionEvent? {
        guard let rawType = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return nil }
        switch type {
        case .began:
            return .interruptionBegan
        case .ended:
            let rawOptions = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            return .interruptionEnded(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }

    static func routeChange(from userInfo: [AnyHashable: Any]?) -> RouteChange? {
        guard let rawReason = userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        else { return nil }
        switch reason {
        case .newDeviceAvailable:
            return .newDeviceAvailable
        case .oldDeviceUnavailable:
            return .oldDeviceUnavailable
        case .routeConfigurationChange, .wakeFromSleep, .noSuitableRouteForCategory:
            return .configurationChanged
        case .categoryChange, .override, .unknown:
            // Caused by the app's own session setup, not by the user or the hardware.
            return nil
        @unknown default:
            return nil
        }
    }
}
#else
/// macOS has no audio session; the engine talks to the default input device directly.
/// Device changes arrive as engine configuration changes instead.
struct SystemAudioSession: AudioSessionControlling {
    func activate() throws {}
    func deactivate() {}
    var events: AsyncStream<AudioSessionEvent> { AsyncStream { $0.finish() } }
}
#endif
