import AppKit
import AVFoundation
import Carbon
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var controller: MurrController
    @Environment(\.appearsActive) private var appearsActive
    @State private var section: SettingsSection? = .general
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var failure: String?
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var fontSelection = FontSelection()
    @State private var devices: [AudioDeviceOption] = []
    @State private var hotKeyEditor: ShortcutAction?
    @State private var shortcutMonitor: Any?
    @State private var addingSpeaker = false
    @State private var newSpeakerName = ""

    var body: some View {
        let currentSection = section ?? .general
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $section) {
                Section {
                    ForEach(SettingsSection.allCases) { item in
                        Label(item.rawValue, systemImage: item.symbol)
                            .tag(item)
                    }
                } header: {
                    Color.clear
                        .frame(height: 0)
                        .accessibilityHidden(true)
                }
                .collapsible(false)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                switch currentSection {
                case .general: general
                case .language: languages
                case .appearance: appearance
                case .audio: audio
                case .models: ModelSettings(controller: controller)
                }
            }
            .navigationTitle(currentSection.rawValue)
        }
        .frame(minWidth: 700, minHeight: 480)
        .onAppear(perform: refreshPermissions)
        .onChange(of: appearsActive) { _, active in
            if active { refreshPermissions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .onDisappear(perform: stopRecordingShortcut)
        .alert("Murr Settings", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
        .alert("Add Voiceprint", isPresented: $addingSpeaker) {
            TextField("Name (e.g. Alice)", text: $newSpeakerName)
            Button("Cancel", role: .cancel) { newSpeakerName = "" }
            Button("Record") {
                let name = newSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                newSpeakerName = ""
                guard !name.isEmpty else { return }
                controller.voiceprint.startEnrollment(
                    name: name,
                    isMe: name.caseInsensitiveCompare("Me") == .orderedSame,
                    deviceUID: controller.preferences.microphoneUID,
                    downloads: controller.modelDownloads,
                    permissions: controller.permissions
                )
            }
            .disabled(newSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Enter a name, then have this person speak naturally for about 5 seconds. Only a local voiceprint vector is saved.")
        }
    }

    private var general: some View {
        Form {
            Section("Startup") {
                Toggle("Open at Login", isOn: $login)
                    .onChange(of: login) { _, value in
                        do {
                            if value { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch { failure = error.localizedDescription }
                    }
            }
            Section {
                Toggle("Show Live Captions on Desktop", isOn: $controller.preferences.showLiveCaptionsOnDesktop)
                Toggle("Always on Top", isOn: $controller.preferences.pinned)
                    .disabled(!controller.preferences.showLiveCaptionsOnDesktop)
                Toggle("Hide on Desktop When Paused", isOn: $controller.preferences.hideWhenPaused)
                    .disabled(!controller.preferences.showLiveCaptionsOnDesktop)
            } header: {
                Text("Caption Window")
            } footer: {
                Text(controller.preferences.showLiveCaptionsOnDesktop
                     ? "Show live captions on the desktop while saving transcripts to Archives."
                     : "Desktop captions and mascot are hidden. Audio continues to be transcribed and saved to Archives in the background.")
            }
            Section("Global Shortcuts") {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent(action.label) {
                        Button(hotKeyEditor == action ? "Press Shortcut…" : controller.preferences.hotKey(action).label) {
                            record(action)
                        }
                        .monospaced()
                        .accessibilityLabel("Shortcut for \(action.label)")
                        if controller.shortcutErrors.contains(action) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .help("This shortcut could not be registered. Choose a different combination.")
                                .accessibilityLabel("Shortcut unavailable")
                        }
                    }
                }
                if !controller.preferences.shortcuts.isEmpty {
                    Button("Restore Shortcuts") { controller.preferences.shortcuts = [:] }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var languages: some View {
        Form {
            Section("Recognition and Translation") {
                languagePicker("Source Language", selection: $controller.preferences.sourceLanguage, automatic: true)
                if controller.preferences.sourceLanguage == "auto" {
                    Toggle("Show Detected Language Changes", isOn: $controller.preferences.languageNotices)
                }
                Toggle("Translate Captions", isOn: $controller.preferences.translates)
                if controller.preferences.translates {
                    languagePicker("Target Language", selection: $controller.preferences.targetLanguage, automatic: false)
                    Picker("Show", selection: $controller.preferences.captionMode) {
                        ForEach(CaptionMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var appearance: some View {
        let style = controller.preferences.appearance
        let previewMode: CaptionMode = controller.preferences.translates ? controller.preferences.captionMode : .bilingual
        return Form {
            Section("Preview") {
                CaptionText(original: "The sound of words", translated: "听见每一句话", mode: previewMode,
                            appearance: style, width: 450)
                    .frame(maxWidth: .infinity, minHeight: 82)
                    .padding(8)
                    .background(style.background.color.opacity(style.backgroundOpacity), in: RoundedRectangle(cornerRadius: 12))
            }
            Section("Typography") {
                LabeledContent("Font") {
                    Button(style.fontName ?? "System Font") {
                        fontSelection.open(current: style.fontName) { controller.preferences.appearance.fontName = $0 }
                    }
                    if style.fontName != nil { Button("Use System Font") { controller.preferences.appearance.fontName = nil } }
                }
                sizeSlider("Original Size", value: $controller.preferences.appearance.originalSize)
                sizeSlider("Translation Size", value: $controller.preferences.appearance.translationSize)
                Stepper("Maximum Lines per Segment: \(style.lines)", value: $controller.preferences.appearance.lines, in: 1...6)
            }
            Section("Colors") {
                colorRow("Original", color: $controller.preferences.appearance.originalColor,
                         opacity: $controller.preferences.appearance.originalOpacity)
                colorRow("Translation", color: $controller.preferences.appearance.translationColor,
                         opacity: $controller.preferences.appearance.translationOpacity)
                colorRow("Background", color: $controller.preferences.appearance.background,
                         opacity: $controller.preferences.appearance.backgroundOpacity)
                if style != CaptionAppearance() {
                    Button("Restore Appearance") { controller.preferences.appearance = CaptionAppearance() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var audio: some View {
        let mode = controller.preferences.mode
        let permissions = controller.permissions
        return Form {
            Section("Input") {
                Picker("Audio Source", selection: Binding(get: { controller.preferences.mode }, set: { nextMode in
                    var source = controller.preferences.input
                    source.mode = nextMode
                    controller.chooseSource(source)
                    permissions.refresh()
                })) {
                    ForEach(InputMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .disabled(controller.phase.busy)
                if mode.usesMicrophone {
                    Picker("Microphone", selection: Binding(get: { controller.preferences.microphoneUID ?? "" }, set: { uid in
                        var source = controller.preferences.input
                        source.deviceUID = uid.isEmpty ? nil : uid
                        controller.chooseSource(source)
                    })) {
                        Text("System Default").tag("")
                        if let saved = controller.preferences.microphoneUID, !devices.contains(where: { $0.uid == saved }) {
                            Text("Disconnected Microphone").tag(saved)
                        }
                        ForEach(devices) { Text($0.name).tag($0.uid) }
                    }
                    .disabled(controller.phase.busy)
                }
            }
            Section {
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(
                            value: $controller.preferences.microphoneNoiseThresholdDB,
                            in: VoiceGate.microphoneThresholdDBRange,
                            step: 1
                        )
                        .accessibilityLabel("Microphone Noise Gate Threshold")
                        Text("\(Int(controller.preferences.microphoneNoiseThresholdDB.rounded())) dB")
                            .monospacedDigit()
                            .frame(width: 52, alignment: .trailing)
                    }
                } label: {
                    Text("Noise Gate Threshold")
                    Text(noiseGateRangeLabel(for: controller.preferences.microphoneNoiseThresholdDB))
                }
                if controller.preferences.microphoneNoiseThresholdDB != VoiceGate.defaultMicrophoneThresholdDB {
                    Button("Restore Default (\(Int(VoiceGate.defaultMicrophoneThresholdDB)) dB)") {
                        controller.preferences.microphoneNoiseThresholdDB = VoiceGate.defaultMicrophoneThresholdDB
                    }
                }
                Toggle("Neural Speech Filter (Silero VAD)", isOn: $controller.preferences.neuralVadEnabled)
                LabeledContent {
                    let downloads = controller.modelDownloads
                    if downloads.downloadingVad {
                        if downloads.vadProgress > 0 {
                            ProgressView(value: downloads.vadProgress)
                                .frame(width: 80)
                            Text("\(Int((downloads.vadProgress * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Button("Cancel") { downloads.cancel() }
                    } else if downloads.vadInstalled {
                        Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        Button("Delete Model", role: .destructive) {
                            downloads.deleteVadModel()
                        }
                        .disabled(controller.phase.busy || controller.phase.isListening)
                    } else {
                        Button("Download (\(SileroVadModel.sizeLabel))") {
                            Task { _ = await downloads.downloadVad() }
                        }
                        .disabled(downloads.isDownloadingAny)
                    }
                } label: {
                    Text("Local Speech Detector")
                    Text("Uses on-device Silero VAD to reject keyboards, clicks, music, and non-speech sounds.")
                }
            } header: {
                Text("Microphone Noise Filter")
            } footer: {
                Text("Sounds quieter than this threshold (such as distant voices beyond ~3 m or ambient room noise) are ignored as background noise. Higher dB values filter out more distant sound. When Silero VAD is installed and enabled, non-speech sounds are also filtered locally.")
            }
            Section("Permissions") {
                if mode.usesMicrophone {
                    LabeledContent("Microphone") {
                        switch permissions.microphone {
                        case .authorized, .prompted:
                            Label("Allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        case .notDetermined:
                            if permissions.requestingMicrophone {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Allow") { Task { await permissions.requestMicrophone() } }
                            }
                        case .denied:
                            Button("Open Microphone Settings") { permissions.openMicrophoneSettings() }
                        }
                    }
                }
                if mode.usesSystem {
                    LabeledContent("System Audio Recording") {
                        switch permissions.systemAudio {
                        case .authorized, .prompted:
                            Label("Allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        case .notDetermined:
                            if permissions.requestingSystemAudio {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Request Access") { Task { await permissions.requestSystemAudio() } }
                                    .disabled(controller.phase.busy || controller.phase.isListening)
                            }
                        case .denied:
                            Label("Check Settings", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                        Button("Open System Settings") { permissions.openSystemAudioSettings() }
                    }
                }
            }
            voiceprintSection
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshPermissions)
        .task { await controller.modelDownloads.refresh() }
        .task {
            for await updated in AudioDevices.inputStream() {
                devices = updated
            }
        }
        .onChange(of: controller.voiceprint.library) { _, _ in
            controller.refreshActiveVoiceprint()
        }
        .onChange(of: controller.modelDownloads.voiceprintInstalled) { _, _ in
            controller.refreshActiveVoiceprint()
        }
        .onChange(of: controller.modelDownloads.vadInstalled) { _, _ in
            controller.refreshActiveVad()
        }
        .onChange(of: controller.voiceprint.failure) { _, message in
            if let message {
                failure = message
                controller.voiceprint.failure = nil
            }
        }
    }

    private var voiceprintSection: some View {
        let voiceprint = controller.voiceprint
        let downloads = controller.modelDownloads
        return Section {
            Toggle("Identify Speakers", isOn: $controller.preferences.voiceprintEnabled)
            switch voiceprint.state {
            case .downloadingModel(let targetName):
                LabeledContent("Downloading Local Model for \(targetName)…") {
                    voiceprintDownloadControls(downloads: downloads, cancelEnrollment: true)
                }
            case .recording(let targetName, let progress, let voiceActive):
                LabeledContent {
                    HStack(spacing: 8) {
                        Image(systemName: voiceActive ? "waveform" : "mic.fill")
                            .foregroundStyle(voiceActive ? Color.accentColor : Color.secondary)
                        ProgressView(value: progress)
                            .frame(width: 96)
                        Button("Cancel") { voiceprint.cancel() }
                    }
                } label: {
                    Text("Listening for \(targetName)…")
                    Text("Speak naturally for about 5 seconds.")
                }
            case .processing(let targetName):
                LabeledContent("Extracting Local Voiceprint for \(targetName)…") {
                    ProgressView().controlSize(.small)
                }
            case .idle:
                LabeledContent {
                    if downloads.downloadingVoiceprint {
                        voiceprintDownloadControls(downloads: downloads, cancelEnrollment: false)
                    } else if downloads.voiceprintInstalled {
                        Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        Button("Delete Model", role: .destructive) {
                            downloads.deleteVoiceprintModel()
                        }
                        .disabled(controller.phase.busy || controller.phase.isListening)
                    } else {
                        Button("Download (\(VoiceprintModel.sizeLabel))") {
                            Task { _ = await downloads.downloadVoiceprint() }
                        }
                        .disabled(downloads.isDownloadingAny)
                    }
                } label: {
                    Text("Local Speaker Model")
                    Text("Distinguishes Speaker 1, Speaker 2, … automatically on this Mac.")
                }

                ForEach(voiceprint.speakers) { speaker in
                    LabeledContent {
                        HStack(spacing: 8) {
                            Button("Re-record") {
                                voiceprint.startEnrollment(
                                    name: speaker.name,
                                    isMe: speaker.isMe,
                                    existingID: speaker.id,
                                    deviceUID: controller.preferences.microphoneUID,
                                    downloads: downloads,
                                    permissions: controller.permissions
                                )
                            }
                            .disabled(controller.phase.busy || downloads.isDownloadingAny)
                            Button("Remove", role: .destructive) {
                                voiceprint.remove(id: speaker.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(SpeakerAppearance.color(for: speaker.name))
                                .frame(width: 8, height: 8)
                            Text(speaker.name)
                        }
                        Text("Recorded \(speaker.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    }
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        if !voiceprint.hasMe {
                            Button("Record My Voice") {
                                voiceprint.startEnrollment(
                                    name: "Me",
                                    isMe: true,
                                    deviceUID: controller.preferences.microphoneUID,
                                    downloads: downloads,
                                    permissions: controller.permissions
                                )
                            }
                            .disabled(controller.phase.busy || downloads.isDownloadingAny)
                        }
                        Button("Add Person…") {
                            newSpeakerName = ""
                            addingSpeaker = true
                        }
                        .disabled(controller.phase.busy || downloads.isDownloadingAny)
                        if voiceprint.hasEnrolledSpeakers {
                            Button("Clear All", role: .destructive) {
                                controller.clearAllVoiceprints()
                            }
                        }
                    }
                } label: {
                    Text("Named Voiceprints")
                    Text(voiceprint.hasEnrolledSpeakers
                         ? "\(voiceprint.speakers.count) saved locally · Or click any speaker tag in Archives"
                         : "Tip: Click any Speaker 1 / Speaker 2 tag in Archives to name & remember them")
                }
            }
        } header: {
            Text("Voiceprints (On-Device)")
        } footer: {
            Text("Automatically separates different speakers (Speaker 1, Speaker 2, …) and recognizes enrolled voiceprints by name in both microphone and meeting audio. Stored locally as mathematical vectors only — no audio or voiceprint is ever uploaded, and you can clear any or all data at any time.")
        }
    }

    @ViewBuilder
    private func voiceprintDownloadControls(downloads: ModelDownloads, cancelEnrollment: Bool) -> some View {
        if downloads.voiceprintProgress > 0 {
            ProgressView(value: downloads.voiceprintProgress)
                .frame(width: 80)
            Text("\(Int((downloads.voiceprintProgress * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        } else {
            ProgressView().controlSize(.small)
        }
        Button("Cancel") {
            downloads.cancel()
            if cancelEnrollment { controller.voiceprint.cancel() }
        }
    }

    private func noiseGateRangeLabel(for db: Double) -> String {
        switch db {
        case ..<(-41): "Wide · Sensitive (> 3 m)"
        case (-41)...(-32): "Nearby · Around 3 m (Default)"
        case (-31)...(-24): "Desk · Within ~1 m"
        default: "Close · Within ~0.5 m"
        }
    }

    private func sizeSlider(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: 12...56, step: 1).accessibilityLabel(title)
            Text("\(Int(value.wrappedValue)) pt").monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }

    private func colorRow(_ title: String, color: Binding<ColorValue>, opacity: Binding<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 86, alignment: .leading)
            ColorPicker(title, selection: Binding(get: { color.wrappedValue.color }, set: { color.wrappedValue = ColorValue($0) }),
                        supportsOpacity: false).labelsHidden()
            Slider(value: opacity, in: 0...1, step: 0.01).accessibilityLabel("\(title) Opacity")
            Text("\(Int((opacity.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }

    private func refreshPermissions() {
        controller.permissions.refresh()
    }

    private func record(_ action: ShortcutAction) {
        stopRecordingShortcut()
        hotKeyEditor = action
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                stopRecordingShortcut()
                return nil
            }
            let allowed = event.modifierFlags.intersection([.control, .option, .command, .shift])
            guard allowed.contains(.control) || allowed.contains(.option) || allowed.contains(.command) else {
                NSSound.beep()
                return nil
            }
            var modifiers: UInt32 = 0
            if allowed.contains(.control) { modifiers |= UInt32(controlKey) }
            if allowed.contains(.option) { modifiers |= UInt32(optionKey) }
            if allowed.contains(.shift) { modifiers |= UInt32(shiftKey) }
            if allowed.contains(.command) { modifiers |= UInt32(cmdKey) }
            controller.preferences.shortcuts[action] = HotKey(code: UInt32(event.keyCode), modifiers: modifiers)
            stopRecordingShortcut()
            return nil
        }
    }

    private func stopRecordingShortcut() {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        hotKeyEditor = nil
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case language = "Language"
    case appearance = "Appearance"
    case audio = "Audio"
    case models = "Models"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .language: "globe"
        case .appearance: "paintbrush"
        case .audio: "waveform"
        case .models: "cpu"
        }
    }
}

func languagePicker(_ title: String, selection: Binding<String>, automatic: Bool,
                    choices: [String] = LanguageChoice.common) -> some View {
    Picker(title, selection: selection) {
        if automatic { Text("Detect Automatically").tag("auto") }
        ForEach(Array(Set(choices + (selection.wrappedValue == "auto" ? [] : [selection.wrappedValue])))
            .map { LanguageChoice(id: $0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            Text($0.name).tag($0.id)
        }
    }
}

@MainActor
private final class FontSelection: NSObject, NSFontChanging {
    private var callback: ((String) -> Void)?
    private var base = NSFont.systemFont(ofSize: 20)

    func open(current: String?, select: @escaping (String) -> Void) {
        callback = select
        base = current.flatMap { NSFont(name: $0, size: 20) } ?? .systemFont(ofSize: 20)
        let fonts = NSFontManager.shared
        fonts.target = self
        fonts.setSelectedFont(base, isMultiple: false)
        fonts.orderFrontFontPanel(nil)
    }

    func changeFont(_ sender: NSFontManager?) {
        if let font = sender?.convert(base) {
            base = font
            callback?(font.fontName)
        }
    }
}
