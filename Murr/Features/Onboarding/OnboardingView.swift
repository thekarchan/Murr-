import AppKit
import SwiftUI

struct OnboardingView: View {
    @Bindable var controller: MurrController
    let close: () -> Void

    @Environment(\.appearsActive) private var appearsActive

    private var permissions: PermissionCenter { controller.permissions }
    private var downloads: ModelDownloads { controller.modelDownloads }
    private var mode: InputMode { controller.preferences.mode }
    private var permissionsReady: Bool { permissions.hasRequiredPermissions(for: controller.preferences) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 14)

            Divider()

            Form {
                permissionsSection
                modelsSection
            }
            .formStyle(.grouped)

            Divider()

            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 490, idealHeight: 560)
        .onAppear {
            permissions.refresh()
        }
        .onChange(of: appearsActive) { _, active in
            if active {
                permissions.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
        .task {
            await downloads.refresh()
        }
        .alert("Model Download", isPresented: Binding(
            get: { downloads.failure != nil },
            set: { if !$0 { downloads.failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(downloads.failure ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Murr")
                    .font(.title2.weight(.semibold))
                Text("Native caption app running local models.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }

    private var permissionsSection: some View {
        Section {
            Picker("Audio Source", selection: Binding(
                get: { controller.preferences.mode },
                set: { nextMode in
                    var source = controller.preferences.input
                    source.mode = nextMode
                    controller.chooseSource(source)
                    permissions.refresh()
                }
            )) {
                ForEach(InputMode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .disabled(controller.phase.busy)

            if mode.usesMicrophone {
                microphoneRow
            }

            if mode.usesSystem {
                systemAudioRow
            }

            if controller.preferences.engine == .apple && permissions.speechRecognition != .authorized {
                speechRecognitionRow
            }
        } header: {
            Text("Required Permissions")
        } footer: {
            if mode.usesSystem && permissions.systemAudio != .authorized {
                Text("In System Settings → Privacy & Security → Screen & System Audio Recording, ensure Murr is enabled under System Audio Recording Only (or Screen & System Audio Recording).")
            }
        }
    }

    private var microphoneRow: some View {
        LabeledContent {
            switch permissions.microphone {
            case .authorized, .prompted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
            case .notDetermined:
                if permissions.requestingMicrophone {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Allow") {
                        Task { await permissions.requestMicrophone() }
                    }
                }
            case .denied:
                HStack(spacing: 8) {
                    Label("Denied", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                    Button("Open Settings…") {
                        permissions.openMicrophoneSettings()
                    }
                }
            }
        } label: {
            Label("Microphone", systemImage: "mic.fill")
            Text("Captures your voice for meetings, calls, and dictation.")
        }
    }

    private var systemAudioRow: some View {
        LabeledContent {
            switch permissions.systemAudio {
            case .authorized:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
            case .prompted:
                HStack(spacing: 8) {
                    Label("Requested", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout.weight(.medium))
                    Button("Settings…") {
                        permissions.openSystemAudioSettings()
                    }
                    .controlSize(.small)
                }
            case .notDetermined:
                if permissions.requestingSystemAudio {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Request Access") {
                        Task { await permissions.requestSystemAudio() }
                    }
                    .disabled(controller.phase.busy || controller.phase.isListening)
                }
            case .denied:
                HStack(spacing: 8) {
                    Label("Check Settings", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                    Button("Open Settings…") {
                        permissions.openSystemAudioSettings()
                    }
                }
            }
        } label: {
            Label("System Audio Recording", systemImage: "speaker.wave.2.fill")
            Text(permissions.systemAudioError ?? "Captures audio playing from apps, videos, and calls on this Mac.")
        }
    }

    private var speechRecognitionRow: some View {
        LabeledContent {
            switch permissions.speechRecognition {
            case .authorized, .prompted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
            case .notDetermined:
                if permissions.requestingSpeech {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Allow") {
                        Task { await permissions.requestSpeechRecognition() }
                    }
                }
            case .denied:
                HStack(spacing: 8) {
                    Label("Denied", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                    Button("Open Settings…") {
                        permissions.openSpeechSettings()
                    }
                }
            }
        } label: {
            Label("Speech Recognition", systemImage: "waveform.badge.mic")
            Text("Required when using Apple Speech recognition.")
        }
    }

    private var modelsSection: some View {
        Section {
            ForEach(SpeechModel.allCases) { model in
                starterModelRow(model)
            }
        } header: {
            Text("Models (Download as Needed)")
        } footer: {
            Text("Download only the model that matches your languages — one model is enough for automatic language detection.")
        }
    }

    private func starterModelRow(_ model: SpeechModel) -> some View {
        LabeledContent {
            if downloads.downloading == model {
                HStack(spacing: 8) {
                    if downloads.progress > 0 {
                        ProgressView(value: downloads.progress)
                            .frame(width: 76)
                            .accessibilityLabel("Download progress")
                        Text("\(Int((downloads.progress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Button("Cancel") {
                        downloads.cancel()
                    }
                }
            } else if downloads.installed.contains(model) {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
            } else {
                Button("Download") {
                    downloads.download(model)
                }
                .disabled(downloads.downloading != nil)
            }
        } label: {
            Text(model.displayLabel)
            Text(model.languageSummary)
        }
    }

    private var footer: some View {
        let readyToStart = permissionsReady && downloads.hasInstalledModel && !controller.phase.isListening && !controller.phase.busy
        return HStack(spacing: 10) {
            Spacer()

            if !permissionsReady {
                Text("Grant required permissions above")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Later") {
                    close()
                }
                .keyboardShortcut(.cancelAction)
            } else {
                Button(readyToStart ? "Start Captions" : "Done") {
                    permissions.onboardingCompleted = true
                    close()
                    if !controller.phase.isListening && !controller.phase.busy {
                        controller.toggleCapture()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
    }
}
