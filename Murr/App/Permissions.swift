import AppKit
@preconcurrency import AVFoundation
import CoreAudio
import CoreGraphics
import Observation
@preconcurrency import Speech

enum PermissionState: Equatable, Sendable {
    case authorized
    case prompted
    case notDetermined
    case denied

    var isReady: Bool {
        self == .authorized || self == .prompted
    }
}

@MainActor @Observable
final class PermissionCenter {
    private static let onboardingKey = "onboardingCompleted"
    private static let systemAudioRequestedKey = "systemAudioRequested"

    private(set) var microphone: PermissionState = .notDetermined
    private(set) var systemAudio: PermissionState = .notDetermined
    private(set) var speechRecognition: PermissionState = .notDetermined
    private(set) var requestingMicrophone = false
    private(set) var requestingSystemAudio = false
    private(set) var requestingSpeech = false
    private(set) var systemAudioError: String?

    var onboardingCompleted: Bool {
        didSet { UserDefaults.standard.set(onboardingCompleted, forKey: Self.onboardingKey) }
    }

    init() {
        onboardingCompleted = UserDefaults.standard.bool(forKey: Self.onboardingKey)
        refresh()
    }

    func refresh() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphone = .authorized
        case .notDetermined:
            microphone = .notDetermined
        case .denied, .restricted:
            microphone = .denied
        @unknown default:
            microphone = .denied
        }

        if CGPreflightScreenCaptureAccess() {
            systemAudioError = nil
            systemAudio = .authorized
        } else if systemAudioError != nil {
            systemAudio = .denied
        } else if UserDefaults.standard.bool(forKey: Self.systemAudioRequestedKey) {
            systemAudio = .prompted
        } else {
            systemAudio = .notDetermined
        }

        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            speechRecognition = .authorized
        case .notDetermined:
            speechRecognition = .notDetermined
        case .denied, .restricted:
            speechRecognition = .denied
        @unknown default:
            speechRecognition = .denied
        }
    }

    func hasRequiredPermissions(for preferences: Preferences) -> Bool {
        if preferences.mode.usesMicrophone, microphone != .authorized {
            return false
        }
        if preferences.mode.usesSystem, !systemAudio.isReady {
            return false
        }
        if preferences.engine == .apple, speechRecognition == .denied {
            return false
        }
        return true
    }

    func requestMicrophone() async {
        refresh()
        if microphone == .denied {
            openMicrophoneSettings()
            return
        }
        guard !requestingMicrophone else { return }
        requestingMicrophone = true
        defer {
            requestingMicrophone = false
            refresh()
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }

    func requestSystemAudio() async {
        guard !requestingSystemAudio else { return }
        requestingSystemAudio = true
        systemAudioError = nil
        defer {
            requestingSystemAudio = false
            refresh()
        }
        do {
            try await Self.probeSystemAudioTap()
            UserDefaults.standard.set(true, forKey: Self.systemAudioRequestedKey)
        } catch {
            systemAudioError = error.localizedDescription
        }
    }

    func requestSpeechRecognition() async {
        refresh()
        if speechRecognition == .denied {
            openSpeechSettings()
            return
        }
        guard !requestingSpeech else { return }
        requestingSpeech = true
        defer {
            requestingSpeech = false
            refresh()
        }
        _ = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    func markSystemAudioRequested() {
        systemAudioError = nil
        UserDefaults.standard.set(true, forKey: Self.systemAudioRequestedKey)
        refresh()
    }

    func openMicrophoneSettings() {
        openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    func openSystemAudioSettings() {
        openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    func openSpeechSettings() {
        openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
    }

    private func openPane(_ rawURL: String) {
        if let url = URL(string: rawURL) {
            NSWorkspace.shared.open(url)
        }
    }

    @concurrent private static func probeSystemAudioTap() async throws {
        let own = AudioDevices.processObject(for: getpid()).map { [$0] } ?? []
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: own)
        description.name = "Murr System Audio Setup"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var device = AudioObjectID(kAudioObjectUnknown)
        var callback: AudioDeviceIOProcID?
        defer {
            if let callback {
                AudioDeviceStop(device, callback)
                AudioDeviceDestroyIOProcID(device, callback)
            }
            if device != kAudioObjectUnknown {
                AudioHardwareDestroyAggregateDevice(device)
            }
            if tap != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(tap)
            }
        }

        try checkAudio(AudioHardwareCreateProcessTap(description, &tap), "Could not create the system audio tap")
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Murr System Audio Setup",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ]
        ]
        try checkAudio(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device), "Could not create the system audio capture device")
        try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, _, _, _, _ in }, "Could not attach the system audio callback")
        try checkAudio(AudioDeviceStart(device, callback), "Could not request system audio recording access")
        try? await Task.sleep(for: .milliseconds(400))
    }
}
