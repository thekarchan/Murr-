import AppKit
import Speech
import SwiftUI
@preconcurrency import Translation

struct ModelSettings: View {
    @Bindable var controller: MurrController
    @State private var appleLanguage = "en-US"
    @State private var appleStatus = ""
    @State private var appleBusy = false
    @State private var translationSource = "en-US"
    @State private var translationTarget = "zh-CN"
    @State private var appleFailure: String?

    private var downloads: ModelDownloads { controller.modelDownloads }
    private var activeFailure: Binding<Bool> {
        Binding(
            get: { appleFailure != nil || downloads.failure != nil },
            set: {
                if !$0 {
                    appleFailure = nil
                    downloads.failure = nil
                }
            }
        )
    }

    var body: some View {
        let engine = controller.preferences.engine
        Form {
            Section {
                Picker("Engine", selection: $controller.preferences.engine) {
                    ForEach(SpeechEngine.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Performance", selection: $controller.preferences.lowLatency) {
                    Text("Low Latency").tag(true)
                    Text("Balanced").tag(false)
                }
            } header: {
                Text("Speech Engine")
            } footer: {
                Text("Engine and model changes apply when recognition restarts.")
            }

            if engine != .apple {
                Section {
                    if engine == .automatic || engine == .senseVoice {
                        modelRow(.senseVoice)
                    }
                    if engine == .automatic || engine == .whisper {
                        modelRow(.tiny)
                        modelRow(.turbo)
                        if engine == .whisper || (downloads.installed.contains(.tiny) && downloads.installed.contains(.turbo)) {
                            Picker("Preferred Whisper Model", selection: $controller.preferences.model) {
                                ForEach([SpeechModel.tiny, .turbo]) { Text($0.title).tag($0) }
                            }
                        }
                    }
                } header: {
                    Text("Models (Download as Needed)")
                } footer: {
                    Text("Download only the model that matches your languages — one installed model is enough for automatic language detection.")
                }
            }

            if #available(macOS 26.0, *), engine == .automatic || engine == .apple {
                Section {
                    languagePicker("Model Language", selection: $appleLanguage, automatic: false)
                    LabeledContent(appleStatus.isEmpty ? "Checking Availability…" : appleStatus) {
                        if appleBusy {
                            ProgressView().controlSize(.small)
                        } else if appleStatus == "Installed" {
                            Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        } else if appleStatus == "Available to Download" {
                            Button("Download") { installApple() }
                        }
                    }
                } header: {
                    Text(engine == .apple ? "Apple Speech" : "Apple Speech (Optional · Single Language)")
                } footer: {
                    Text("Built-in macOS speech recognition when a specific source language is selected in Language settings.")
                }
            }

            if #available(macOS 26.0, *), controller.preferences.translates {
                Section("Apple Translation") {
                    TranslationModels(source: $translationSource, target: $translationTarget)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let source = controller.preferences.sourceLanguage
            if source != "auto" {
                appleLanguage = source
                translationSource = source
            }
            translationTarget = controller.preferences.targetLanguage
        }
        .task { await downloads.refresh() }
        .task(id: appleLanguage) { await checkApple() }
        .alert("Models", isPresented: activeFailure) {
            Button("OK", role: .cancel) {}
        } message: { Text(appleFailure ?? downloads.failure ?? "") }
    }

    private func modelRow(_ model: SpeechModel) -> some View {
        LabeledContent {
            if downloads.downloading == model {
                if downloads.progress > 0 {
                    ProgressView(value: downloads.progress)
                        .frame(width: 72)
                        .accessibilityLabel("Download progress")
                    Text("\(Int((downloads.progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                } else {
                    ProgressView().controlSize(.small)
                }
                Button("Cancel") { downloads.cancel() }
            } else if downloads.installed.contains(model) {
                Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                Button("Delete", role: .destructive) { downloads.delete(model) }
                    .disabled(controller.phase.isListening || controller.phase.busy)
            } else {
                Button("Download") { downloads.download(model) }.disabled(downloads.downloading != nil)
            }
        } label: {
            Text(model.displayLabel)
            Text(model.languageSummary)
        }
    }

    private func checkApple() async {
        guard #available(macOS 26.0, *) else { return }
        guard let module = await AppleSpeechAssets.module(for: appleLanguage) else { appleStatus = "Unavailable"; return }
        switch await AssetInventory.status(forModules: [module]) {
        case .installed: appleStatus = "Installed"
        case .supported: appleStatus = "Available to Download"
        case .downloading: appleStatus = "Downloading"
        default: appleStatus = "Unavailable"
        }
    }

    @available(macOS 26.0, *)
    private func installApple() {
        appleBusy = true
        let language = appleLanguage
        Task {
            do { try await AppleSpeechAssets.install(language: language) }
            catch { appleFailure = error.localizedDescription }
            await checkApple()
            appleBusy = false
        }
    }
}

@available(macOS 26.0, *)
private struct TranslationModels: View {
    @Binding var source: String
    @Binding var target: String
    @State private var choices = LanguageChoice.common
    @State private var status: LanguageAvailability.Status?
    @State private var configuration: TranslationSession.Configuration?
    @State private var error: String?

    var body: some View {
        languagePicker("Translate From", selection: $source, automatic: false, choices: choices)
        languagePicker("Translate To", selection: $target, automatic: false, choices: choices)
        LabeledContent(statusLabel) {
            if status == .installed {
                Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else if status == .supported {
                Button("Download") {
                    if configuration == nil {
                        configuration = .init(source: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
                    } else {
                        configuration?.invalidate()
                    }
                }
            }
            Button("System Languages…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .translationTask(configuration) { session in
            do { try await session.prepareTranslation(); await refreshStatus() }
            catch { self.error = error.localizedDescription }
        }
        .task(id: source + "|" + target) {
            configuration = nil
            error = nil
            await refreshStatus()
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }

    private var statusLabel: String {
        switch status {
        case .installed: "Installed"
        case .supported: "Available to Download"
        case .unsupported: "Unavailable"
        default: "Checking Availability…"
        }
    }

    private func refreshStatus() async {
        let result = await Self.availability(source: source, target: target)
        choices = result.0
        status = result.1
    }

    @concurrent private static func availability(source: String, target: String) async -> ([String], LanguageAvailability.Status) {
        let availability = LanguageAvailability()
        let choices = await availability.supportedLanguages.map { $0.minimalIdentifier }
        let status = await availability.status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target))
        return (choices, status)
    }
}
