@preconcurrency import AVFoundation

protocol MicrophonePermission: Sendable {
    /// Returns whether the app may record, asking the user first if they haven't decided.
    func request() async -> Bool
}

struct SystemMicrophonePermission: MicrophonePermission {
    func request() async -> Bool {
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        @unknown default: return false
        }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
        #endif
    }
}
