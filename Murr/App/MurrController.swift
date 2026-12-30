import AVFoundation
import OSLog

@MainActor @Observable
final class MurrController {
    enum Phase: Equatable {
        case idle, starting, listening, stopping, failed(String)
        var busy: Bool { self == .starting || self == .stopping }
        var isListening: Bool { self == .listening }
    }

    private struct Active {
        let id: UUID
        let capture: AudioCapture
        let session: CaptionSession
        let task: Task<Void, Never>
        let origin: UInt64
        let source: CaptureSource
    }

    private static let preferencesEncoder = JSONEncoder()

    var preferences: Preferences {
        didSet {
            guard oldValue != preferences else { return }
            if let data = try? Self.preferencesEncoder.encode(preferences) {
                UserDefaults.standard.set(data, forKey: "preferences")
            }
            onPreferencesChange?(oldValue, preferences)
            if oldValue.translation != preferences.translation {
                translationRevision += 1
                let revision = translationRevision
                let options = preferences.translation
                Task { await translator.configure(options, revision: revision) }
            }
            if oldValue.voiceprintEnabled != preferences.voiceprintEnabled {
                refreshActiveVoiceprint()
            }
            if oldValue.neuralVadEnabled != preferences.neuralVadEnabled {
                refreshActiveVad()
            }
            if oldValue.microphoneNoiseThresholdDB != preferences.microphoneNoiseThresholdDB {
                let rms = VoiceGate.rms(fromDecibels: preferences.microphoneNoiseThresholdDB)
                if let session = active?.session {
                    Task { await session.setMicrophoneNoiseThreshold(rms) }
                }
            }
        }
    }

    let archive = ArchiveStore()
    let models = ModelAssets()
    let permissions = PermissionCenter()
    let modelDownloads: ModelDownloads
    let voiceprint = VoiceprintEnrollment()
    let live = LiveCaptions()
    private(set) var phase: Phase = .idle
    var isWorking: Bool { phase.isListening && live.playbackActive }
    private(set) var archiveRevision = 0
    var archiveVisible = false
    private(set) var currentArchiveID: UUID?
    private(set) var liveArchiveID: UUID?
    private(set) var shortcutErrors: Set<ShortcutAction> = []
    var onPreferencesChange: ((Preferences, Preferences) -> Void)?
    var onPhaseChange: (() -> Void)?
    var showCaptions: (() -> Void)?
    var hideCaptions: (() -> Void)?

    @ObservationIgnored private var active: Active?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var playbackMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var pauseDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var systemTapSuspended = false
    @ObservationIgnored private var translationRevision = 0
    @ObservationIgnored private var stableLanguage: String?
    @ObservationIgnored private var candidateLanguage: String?
    @ObservationIgnored private var pendingFailure: String?
    @ObservationIgnored private var suspendedForSleep = false
    @ObservationIgnored private var shuttingDown = false
    @ObservationIgnored private var pressureMonitor: (any DispatchSourceMemoryPressure)?
    @ObservationIgnored private lazy var translator = LiveTranslation(
        store: archive,
        event: { [weak self] id, text, target in
            await self?.didTranslate(id, text: text, target: target)
        },
        draftEvent: { [weak self] session, text, merges in
            await self?.didTranslateDraft(session, text: text, mergesWithLast: merges)
        },
        notice: { [weak self] message in
            await self?.live.show(message)
        }
    )
    private static let logger = Logger(subsystem: "org.hellokar.Murr", category: "Session")

    init() {
        modelDownloads = ModelDownloads(assets: models)
        let loaded = UserDefaults.standard.data(forKey: "preferences")
            .flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
        preferences = loaded
        if loaded.translates {
            let options = loaded.translation
            Task { await translator.configure(options, revision: 0) }
        }
    }

    func startIfReady() async -> Bool {
        permissions.refresh()
        guard permissions.hasRequiredPermissions(for: preferences) else { return false }
        do {
            _ = try await RecognitionSetup.choose(preferences.recognition, models: models)
        } catch {
            if !permissions.onboardingCompleted {
                return false
            }
        }
        if !permissions.onboardingCompleted {
            permissions.onboardingCompleted = true
        }
        if active == nil, !phase.busy {
            setPhase(.starting)
            let task = Task { await start(openOverlay: true) }
            operation = task
            await task.value
        } else {
            showCaptions?()
        }
        return true
    }

    func toggleCapture() {
        guard !phase.busy else { return }
        if active != nil {
            setPhase(.stopping)
            operation = Task { await stop() }
        } else {
            setPhase(.starting)
            operation = Task { await start(openOverlay: true) }
        }
    }

    func chooseSource(_ source: CaptureSource) {
        guard !phase.busy else { return }
        let previousSettings = preferences.input
        var next = preferences
        next.mode = source.mode
        next.microphoneUID = source.deviceUID
        preferences = next
        refreshSourceBadge()
        guard let previous = active, !previous.source.matchesActiveInput(next.input) else { return }
        setPhase(.starting)
        operation = Task { await switchSource(from: previous, restoring: previousSettings) }
    }

    func toggleAudioSource() {
        guard !phase.busy else { return }
        var source = preferences.input
        source.mode = source.mode == .system ? .microphone : .system
        chooseSource(source)
        if active == nil {
            live.show("Switched to \(source.mode.rawValue)")
        }
    }

    func newArchive() {
        guard let active, phase.isListening else {
            live.show("Start recognition to create an archive.")
            return
        }
        let time = elapsed(from: active.origin)
        let id = currentArchiveID
        let entry = ArchiveEntry(title: active.source.title, source: active.source.title, started: Date())
        currentArchiveID = entry.id
        liveArchiveID = entry.id
        live.reset()
        live.show("New archive started")
        Task {
            do { try await active.session.split(entry, at: time) }
            catch {
                if currentArchiveID == entry.id {
                    currentArchiveID = id
                    liveArchiveID = id
                }
                fail(error.localizedDescription)
            }
        }
    }

    func markArchiveChanged() { archiveRevision += 1 }

    func refreshActiveVoiceprint() {
        guard let session = active?.session else { return }
        let enabled = preferences.voiceprintEnabled
        let currentLibrary = voiceprint.library
        Task {
            if !enabled {
                await session.setVoiceprint(nil)
            } else if await session.updateVoiceprintLibraryIfActive(currentLibrary) {
                return
            } else {
                let matcher = await Task.detached(priority: .utility) {
                    VoiceprintMatcher.makeIfReady(library: currentLibrary)
                }.value
                await session.setVoiceprint(matcher)
            }
        }
    }

    func refreshActiveVad() {
        guard let session = active?.session else { return }
        let enabled = preferences.neuralVadEnabled
        Task {
            let detector: SileroVadDetector? = enabled
                ? await Task.detached(priority: .utility) { SileroVadDetector.makeIfReady() }.value
                : nil
            await session.setNeuralVad(detector)
        }
    }

    @discardableResult
    func claimSpeaker(from oldLabel: String, to newName: String, in sessionID: UUID,
                      rememberVoiceprint: Bool) async throws -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if oldLabel != trimmed {
            try await archive.renameSpeaker(from: oldLabel, to: trimmed, in: sessionID)
        }
        var updatedLibrary: VoiceprintLibrary?
        var savedVoiceprint = false
        if rememberVoiceprint {
            let vectors = try await archive.speakerEmbeddings(label: trimmed, in: sessionID)
            if !vectors.isEmpty {
                try voiceprint.mergeFromSession(name: trimmed, embeddings: vectors)
                updatedLibrary = voiceprint.library
                savedVoiceprint = true
            }
        }
        if currentArchiveID == sessionID || liveArchiveID == sessionID {
            if oldLabel != trimmed {
                live.renameSpeaker(from: oldLabel, to: trimmed)
            }
            if currentArchiveID == sessionID, let session = active?.session {
                await session.renameSpeaker(from: oldLabel, to: trimmed, updatedLibrary: updatedLibrary)
            }
        }
        markArchiveChanged()
        return savedVoiceprint
    }

    func clearAllVoiceprints() {
        voiceprint.clearAll()
        refreshActiveVoiceprint()
        Task {
            try? await archive.clearAllSpeakerEmbeddings()
        }
    }

    func setShortcutError(_ action: ShortcutAction, failed: Bool) {
        if failed { shortcutErrors.insert(action) }
        else { shortcutErrors.remove(action) }
    }

    func systemWillSleep() {
        guard phase.isListening else { return }
        suspendedForSleep = true
        live.show("Audio paused while this Mac sleeps")
        setPhase(.stopping)
        operation = Task { await stop() }
    }

    func systemDidWake() {
        guard suspendedForSleep, !shuttingDown else { return }
        suspendedForSleep = false
        let pending = operation
        operation = Task {
            await pending?.value
            guard !shuttingDown, active == nil, !phase.busy else { return }
            setPhase(.starting)
            await start(openOverlay: false)
            if phase.isListening { live.show("Audio resumed") }
        }
    }

    func shutdown() async {
        shuttingDown = true
        await operation?.value
        await stop()
    }

    private func start(openOverlay: Bool) async {
        live.clearError()
        pendingFailure = nil
        do {
            let next = try await begin(preferences: preferences)
            active = next
            if next.source.mode.usesSystem {
                watchSystemPlayback(captureID: next.id, capture: next.capture)
            }
            if let message = pendingFailure { await stop(failure: message); return }
            setPhase(.listening)
            watchMemoryPressure()
            if openOverlay { showCaptions?() }
        } catch {
            setPhase(.failed(error.localizedDescription))
            live.show(error.localizedDescription, persistent: true)
            if openOverlay { showCaptions?() }
        }
    }

    private func begin(preferences: Preferences, capture: AudioCapture = AudioCapture(), refreshing track: CaptureTrack? = nil) async throws -> Active {
        let source = preferences.input
        if source.mode.usesMicrophone {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            permissions.refresh()
            guard allowed else { throw MurrError("Allow microphone access for Murr in System Settings.") }
        }
        let setup = try await RecognitionSetup.choose(preferences.recognition, models: models)
        await translator.configure(self.preferences.translation, revision: translationRevision)
        let take = try await capture.start(source, refreshing: track)
        if source.mode.usesSystem {
            permissions.markSystemAudioRequested()
        }
        let entry = ArchiveEntry(title: source.title, source: source.title, started: take.started)
        let captureID = UUID()
        let currentLibrary = voiceprint.library
        let matcher: VoiceprintMatcher? = preferences.voiceprintEnabled
            ? await Task.detached(priority: .utility) { VoiceprintMatcher.makeIfReady(library: currentLibrary) }.value
            : nil
        let vadDetector: SileroVadDetector? = preferences.neuralVadEnabled
            ? await Task.detached(priority: .utility) { SileroVadDetector.makeIfReady() }.value
            : nil
        let session = CaptionSession(
            store: archive,
            translator: translator,
            entry: entry,
            voiceprint: matcher,
            neuralVad: vadDetector,
            microphoneNoiseThresholdRMS: VoiceGate.rms(fromDecibels: preferences.microphoneNoiseThresholdDB)
        ) { [weak self] event in
            await self?.receive(event, from: captureID)
        }
        currentArchiveID = entry.id
        liveArchiveID = entry.id
        stableLanguage = nil
        candidateLanguage = nil
        cancelPlaybackMonitor()
        systemTapSuspended = false
        live.reset()
        refreshSourceBadge()
        let task = Task {
            await session.run(capture: take.stream, setup: setup, lowLatency: preferences.lowLatency)
        }
        Self.logger.info("Capture started")
        return Active(id: captureID, capture: capture, session: session, task: task, origin: take.origin, source: source)
    }

    private func switchSource(from previous: Active, refreshing track: CaptureTrack? = nil,
                              restoring previousSettings: CaptureSource? = nil) async {
        do {
            let next = try await begin(preferences: preferences, capture: previous.capture, refreshing: track)
            active = next
            if next.source.mode.usesSystem {
                watchSystemPlayback(captureID: next.id, capture: next.capture)
            }
            await drain(previous, stopInput: false)
            if let message = pendingFailure { await stop(failure: message); return }
            setPhase(.listening)
            live.clearError()
            live.show(track == nil ? "Switched to \(preferences.mode.rawValue)" : "Audio resumed")
        } catch {
            if track != nil || pendingFailure != nil {
                await stop(failure: error.localizedDescription)
            } else {
                let source = previousSettings ?? previous.source
                var next = preferences
                next.mode = source.mode
                next.microphoneUID = source.deviceUID
                preferences = next
                setPhase(.listening)
                live.show(error.localizedDescription, persistent: true)
            }
        }
    }

    private func stop(failure: String? = nil) async {
        guard let active else { return }
        setPhase(.stopping)
        cancelPlaybackMonitor()
        await drain(active)
        await translator.finish()
        pressureMonitor?.cancel()
        pressureMonitor = nil
        self.active = nil
        currentArchiveID = nil
        systemTapSuspended = false
        live.setHoldExpanded(false)
        live.setDraft("")
        live.setPlaybackActive(false)
        refreshSourceBadge()
        Self.logger.info("Capture stopped")
        if let message = pendingFailure ?? failure {
            setPhase(.failed(message))
            live.show(message, persistent: true)
        } else {
            setPhase(.idle)
            if preferences.hideWhenPaused, !suspendedForSleep {
                hideCaptions?()
            }
        }
        pendingFailure = nil
    }

    private func drain(_ active: Active, stopInput: Bool = true) async {
        if stopInput { await active.capture.stop() }
        await active.task.value
        do { try await active.session.finish() }
        catch { pendingFailure = error.localizedDescription }
        markArchiveChanged()
    }

    private func receive(_ event: SessionUpdate, from capture: UUID) {
        let isCurrent = active?.id == capture
        switch event {
        case .draft(let session, let text, let mergesWithLast) where isCurrent && currentArchiveID == session:
            live.setDraft(text, mergesWithLast: mergesWithLast)
        case .caption(let session, let caption):
            markArchiveChanged()
            if isCurrent, currentArchiveID == session {
                live.append(caption)
                detectChange(caption.sourceLanguage)
            }
        case .replaceCaption(let session, let caption):
            markArchiveChanged()
            if isCurrent, currentArchiveID == session {
                live.replace(caption)
                detectChange(caption.sourceLanguage)
            }
        case .renameSpeaker(let session, let oldLabel, let newLabel):
            markArchiveChanged()
            if isCurrent, currentArchiveID == session {
                live.renameSpeaker(from: oldLabel, to: newLabel)
            }
        case .activeTrack where isCurrent:
            refreshSourceBadge()
        case .voice(let speaking) where isCurrent:
            if speaking, systemTapSuspended { break }
            live.setVoiceActive(speaking)
            if speaking { refreshSourceBadge() }
        case .notice(let message) where isCurrent: live.show(message)
        case .captureChanged(let track) where isCurrent && phase.isListening:
            if track == .system, systemTapSuspended { break }
            if let active {
                live.show("Audio input changed")
                setPhase(.starting)
                operation = Task { await switchSource(from: active, refreshing: track) }
            }
        case .failure(let message) where isCurrent: fail(message)
        default: break
        }
    }

    private func watchSystemPlayback(captureID: UUID, capture: AudioCapture) {
        playbackMonitorTask = Task { [weak self] in
            for await hasOutput in AudioDevices.systemPlaybackStream() {
                guard !Task.isCancelled, let self, self.active?.id == captureID else { break }
                if hasOutput {
                    self.pauseDebounceTask?.cancel()
                    self.pauseDebounceTask = nil
                    if self.systemTapSuspended {
                        self.systemTapSuspended = false
                        do {
                            try await capture.resumeSystem()
                            if self.active?.id == captureID {
                                self.refreshSourceBadge()
                            }
                        } catch {
                            if self.active?.id == captureID {
                                self.fail(error.localizedDescription)
                            }
                        }
                    } else {
                        self.refreshSourceBadge()
                    }
                } else {
                    self.pauseDebounceTask?.cancel()
                    self.pauseDebounceTask = Task { [weak self] in
                        do { try await Task.sleep(for: .milliseconds(350)) }
                        catch { return }
                        guard !Task.isCancelled, let self, self.active?.id == captureID else { return }
                        self.systemTapSuspended = true
                        self.live.setDraft("")
                        self.live.setPlaybackActive(false)
                        await capture.suspendSystem()
                    }
                }
            }
        }
    }

    private func cancelPlaybackMonitor() {
        pauseDebounceTask?.cancel()
        pauseDebounceTask = nil
        playbackMonitorTask?.cancel()
        playbackMonitorTask = nil
    }

    private func fail(_ message: String) {
        pendingFailure = message
        live.show(message, persistent: true)
        guard active != nil, phase.isListening else { return }
        setPhase(.stopping)
        operation = Task { await stop(failure: message) }
    }

    private func detectChange(_ language: String) {
        let code = LanguageChoice.base(language)
        guard let old = stableLanguage else { stableLanguage = code; return }
        guard old != code else { candidateLanguage = nil; return }
        if code == candidateLanguage {
            stableLanguage = code
            candidateLanguage = nil
            if preferences.languageNotices {
                let from = LanguageChoice(id: old == "yue" ? "yue-HK" : old).name
                let to = LanguageChoice(id: code == "yue" ? "yue-HK" : code).name
                live.show("\(from) → \(to)")
            }
        } else {
            candidateLanguage = code
        }
    }

    private func didTranslate(_ id: UUID, text: String, target: String) {
        live.update(id, translation: text, target: target)
        markArchiveChanged()
    }

    private func didTranslateDraft(_ session: UUID, text: String, mergesWithLast: Bool) {
        guard currentArchiveID == session else { return }
        live.setDraftTranslation(text, mergesWithLast: mergesWithLast)
    }

    private func watchMemoryPressure() {
        guard pressureMonitor == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.fail("Recognition paused because macOS is low on memory.")
            }
        }
        source.activate()
        pressureMonitor = source
    }

    private func elapsed(from origin: UInt64) -> Double {
        let now = mach_absolute_time()
        return now > origin ? AVAudioTime.seconds(forHostTime: now - origin) : 0
    }

    private func setPhase(_ value: Phase) {
        phase = value
        onPhaseChange?()
    }

    func refreshSourceBadge() {
        let effectiveTrack: CaptureTrack = preferences.mode == .microphone ? .microphone : .system

        switch effectiveTrack {
        case .microphone:
            let micName = AudioDevices.inputName(for: preferences.microphoneUID)
            live.setSourceBadge(CaptionSourceBadge(name: micName, symbol: "mic.fill", icon: nil))
        case .system:
            if let app = AudioDevices.activeSystemAudioApp() {
                live.setSourceBadge(CaptionSourceBadge(name: app.name, symbol: "speaker.wave.2.fill", icon: app.icon))
            } else {
                live.setSourceBadge(CaptionSourceBadge(name: "System Audio", symbol: "speaker.wave.2.fill", icon: nil))
            }
        }
    }
}
