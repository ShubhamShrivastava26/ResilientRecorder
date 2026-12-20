@preconcurrency import AVFoundation

protocol MicrophonePermission: Sendable {
    /// Returns whether the app may record, asking the user first if they haven't decided.
    func request() async -> Bool
}

struct SystemMicrophonePermission: MicrophonePermission {
    var status: MicrophonePermissionStatus {
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .undetermined
        @unknown default: return .denied
        }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
        #endif
    }

    func request() async -> Bool {
        switch status {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            #if os(iOS)
            return await AVAudioApplication.requestRecordPermission()
            #else
            return await AVCaptureDevice.requestAccess(for: .audio)
            #endif
        }
    }
}
