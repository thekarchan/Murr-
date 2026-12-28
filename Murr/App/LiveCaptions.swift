import AppKit
import SwiftUI

struct CaptionSourceBadge: Equatable {
    let name: String
    let symbol: String?
    let icon: NSImage?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.symbol == rhs.symbol && lhs.icon === rhs.icon
    }
}

struct CaptionTextTiming {
    let entryTime: TimeInterval?
    let changeTime: TimeInterval

    init(at time: TimeInterval, entering: Bool, previous: Self? = nil) {
        entryTime = entering ? time : previous?.entryTime
        changeTime = time
    }
}

@MainActor @Observable
final class LiveCaptions {
    private(set) var visible = false
    private(set) var captions: [Caption] = []
    private(set) var draft = ""
    private(set) var draftTranslation = ""
    private(set) var draftMergesWithLast = false
    private(set) var voiceActive = false
    private(set) var playbackActive = false
    private(set) var speechDisplayActive = false
    private(set) var silentIdle = false
    private(set) var userPeekExpanded = false
    private(set) var holdExpandedWhileHovering = false
    private(set) var editingSpeaker = false
    private(set) var notice: String?
    private(set) var persistentNotice: String?
    private(set) var sourceBadge: CaptionSourceBadge?
    @ObservationIgnored var onStateChange: (() -> Void)?
    private var retained: [Caption] = []
    private var currentDraft = ""
    private var currentDraftTranslation = ""
    private var currentDraftMerges = false
    private var toast: Task<Void, Never>?
    private var speechDisplayHoldTask: Task<Void, Never>?
    @ObservationIgnored private var originalTimings: [UUID: CaptionTextTiming] = [:]
    @ObservationIgnored private var translationTimings: [UUID: CaptionTextTiming] = [:]
    @ObservationIgnored private(set) var draftTiming: CaptionTextTiming?
    @ObservationIgnored private(set) var draftTranslationTiming: CaptionTextTiming?
    @ObservationIgnored private var draftHandoffs: [UUID: String] = [:]
    @ObservationIgnored private var translationDraftHandoffs: [UUID: String] = [:]

    var hasCaptions: Bool { !retained.isEmpty }

    var shouldShowCompactMascot: Bool {
        guard persistentNotice == nil else { return false }
        if speechDisplayActive || !currentDraft.isEmpty { return false }
        if userPeekExpanded || holdExpandedWhileHovering || editingSpeaker { return false }
        return true
    }

    func originalTiming(for id: UUID) -> CaptionTextTiming? { originalTimings[id] }
    func translationTiming(for id: UUID) -> CaptionTextTiming? { translationTimings[id] }
    func draftHandoff(for id: UUID) -> String? { draftHandoffs[id] }
    func translationDraftHandoff(for id: UUID) -> String? { translationDraftHandoffs[id] }

    func setVisible(_ visible: Bool) {
        self.visible = visible
        if visible {
            clearAnimationMetadata()
            captions = retained
            draft = currentDraft
            draftTranslation = currentDraftTranslation
            draftMergesWithLast = currentDraftMerges
        } else {
            holdExpandedWhileHovering = false
            editingSpeaker = false
        }
    }

    func reset() {
        retained.removeAll(keepingCapacity: true)
        clearCurrentDraft()
        voiceActive = false
        playbackActive = false
        speechDisplayActive = false
        speechDisplayHoldTask?.cancel()
        speechDisplayHoldTask = nil
        silentIdle = true
        userPeekExpanded = false
        holdExpandedWhileHovering = false
        editingSpeaker = false
        clearAnimationMetadata()
        if visible {
            captions = []
            clearVisibleDraft()
        }
        onStateChange?()
    }

    private func clearAnimationMetadata() {
        originalTimings.removeAll(keepingCapacity: true)
        translationTimings.removeAll(keepingCapacity: true)
        draftTiming = nil
        draftTranslationTiming = nil
        draftHandoffs.removeAll(keepingCapacity: true)
        translationDraftHandoffs.removeAll(keepingCapacity: true)
    }

    private func clearCurrentDraft() {
        currentDraft = ""
        currentDraftTranslation = ""
        currentDraftMerges = false
    }

    private func clearVisibleDraft() {
        draftTiming = nil
        draftTranslationTiming = nil
        draft = ""
        draftTranslation = ""
        draftMergesWithLast = false
    }

    func append(_ new: Caption) {
        let previousDraft = currentDraft
        let previousDraftTranslation = currentDraftTranslation
        let wasMergedInline = currentDraftMerges
        var inserted = new
        if inserted.translation == nil, !previousDraftTranslation.isEmpty, !wasMergedInline {
            inserted.translation = previousDraftTranslation
        }
        retained.append(inserted)
        if retained.count > 500 { retained.removeFirst(retained.count - 500) }
        clearCurrentDraft()
        speechDisplayActive = true
        scheduleSpeechDisplayHold()
        silentIdle = false
        userPeekExpanded = false
        if visible {
            let now = Date.timeIntervalSinceReferenceDate
            originalTimings[inserted.id] = CaptionTextTiming(at: now, entering: true)
            if !previousDraft.isEmpty, !wasMergedInline {
                draftHandoffs[inserted.id] = previousDraft
            }
            if !previousDraftTranslation.isEmpty, !wasMergedInline {
                translationDraftHandoffs[inserted.id] = previousDraftTranslation
            }
            if inserted.translation?.isEmpty == false {
                translationTimings[inserted.id] = CaptionTextTiming(at: now, entering: true)
            }
            trimAnimationMetadata()
            clearVisibleDraft()
            captions = retained
        }
        onStateChange?()
    }

    func replace(_ updated: Caption) {
        let previousDraft = currentDraft
        let previousDraftTranslation = currentDraftTranslation
        let wasMergedInline = currentDraftMerges
        var merged = updated
        let previous: Caption?
        if let index = retained.lastIndex(where: { $0.id == updated.id }) {
            previous = retained[index]
            if merged.translation == nil {
                if wasMergedInline, !previousDraftTranslation.isEmpty {
                    merged.translation = previousDraftTranslation
                    merged.targetLanguage = retained[index].targetLanguage
                } else if let existingTranslation = retained[index].translation {
                    merged.translation = existingTranslation
                    merged.targetLanguage = retained[index].targetLanguage
                }
            }
            retained[index] = merged
        } else {
            if merged.translation == nil, !previousDraftTranslation.isEmpty {
                merged.translation = previousDraftTranslation
            }
            retained.append(merged)
            if retained.count > 500 { retained.removeFirst(retained.count - 500) }
            previous = nil
        }
        clearCurrentDraft()
        speechDisplayActive = true
        scheduleSpeechDisplayHold()
        silentIdle = false
        userPeekExpanded = false
        if visible {
            let now = Date.timeIntervalSinceReferenceDate
            if previous == nil {
                if !previousDraft.isEmpty {
                    draftHandoffs[merged.id] = previousDraft
                }
                if !previousDraftTranslation.isEmpty {
                    translationDraftHandoffs[merged.id] = previousDraftTranslation
                }
            }
            if previous?.original != merged.original {
                originalTimings[merged.id] = CaptionTextTiming(
                    at: now, entering: previous == nil, previous: originalTimings[merged.id]
                )
            }
            if previous?.translation != merged.translation {
                recordTranslationTiming(for: merged.id, previous: previous?.translation, current: merged.translation, now: now)
            }
            trimAnimationMetadata()
            clearVisibleDraft()
            captions = retained
        }
        onStateChange?()
    }

    func update(_ id: UUID, translation: String, target: String) {
        guard let index = retained.lastIndex(where: { $0.id == id }) else { return }
        let previous = retained[index].translation
        retained[index].translation = translation
        retained[index].targetLanguage = target
        if visible {
            if previous != translation {
                recordTranslationTiming(for: id, previous: previous, current: translation, now: Date.timeIntervalSinceReferenceDate)
                trimAnimationMetadata()
            }
            captions = retained
        }
    }

    func renameSpeaker(from oldLabel: String, to newLabel: String) {
        var changed = false
        for index in retained.indices where retained[index].speaker == oldLabel {
            retained[index].speaker = newLabel
            changed = true
        }
        if changed, visible {
            captions = retained
        }
    }

    private func recordTranslationTiming(for id: UUID, previous: String?, current: String?, now: TimeInterval) {
        guard current?.isEmpty == false else {
            translationTimings[id] = nil
            translationDraftHandoffs[id] = nil
            return
        }
        translationTimings[id] = CaptionTextTiming(
            at: now, entering: previous?.isEmpty != false, previous: translationTimings[id]
        )
    }

    private func trimAnimationMetadata() {
        guard originalTimings.count > 64 || translationTimings.count > 64 || draftHandoffs.count > 64 || translationDraftHandoffs.count > 64 else { return }
        let recentIDs = Set(retained.suffix(48).map(\.id))
        originalTimings = originalTimings.filter { recentIDs.contains($0.key) }
        translationTimings = translationTimings.filter { recentIDs.contains($0.key) }
        draftHandoffs = draftHandoffs.filter { recentIDs.contains($0.key) }
        translationDraftHandoffs = translationDraftHandoffs.filter { recentIDs.contains($0.key) }
    }

    func setDraft(_ text: String, mergesWithLast: Bool = false) {
        let wasEmpty = currentDraft.isEmpty
        let changed = currentDraft != text
        let nextMerges = text.isEmpty ? false : mergesWithLast
        let mergeChanged = nextMerges != currentDraftMerges
        if text.isEmpty || mergeChanged {
            currentDraftTranslation = ""
            if visible {
                draftTranslationTiming = nil
                draftTranslation = ""
            }
        }
        currentDraft = text
        currentDraftMerges = nextMerges
        if !text.isEmpty {
            speechDisplayHoldTask?.cancel()
            speechDisplayHoldTask = nil
            speechDisplayActive = true
            silentIdle = false
            userPeekExpanded = false
            voiceActive = true
            playbackActive = true
        } else if speechDisplayActive {
            scheduleSpeechDisplayHold()
        }
        if visible {
            if text.isEmpty {
                draftTiming = nil
            } else if changed || mergeChanged {
                draftTiming = CaptionTextTiming(
                    at: Date.timeIntervalSinceReferenceDate, entering: wasEmpty || mergeChanged, previous: draftTiming
                )
            }
            draft = text
            draftMergesWithLast = currentDraftMerges
        }
        if wasEmpty != text.isEmpty {
            onStateChange?()
        }
    }

    func setDraftTranslation(_ text: String, mergesWithLast: Bool) {
        guard !currentDraft.isEmpty, mergesWithLast == currentDraftMerges else { return }
        let previous = currentDraftTranslation
        currentDraftTranslation = text
        if visible {
            if text.isEmpty {
                draftTranslationTiming = nil
            } else if previous != text {
                draftTranslationTiming = CaptionTextTiming(
                    at: Date.timeIntervalSinceReferenceDate, entering: previous.isEmpty, previous: draftTranslationTiming
                )
            }
            draftTranslation = text
        }
    }

    func setVoiceActive(_ active: Bool) {
        let changed = playbackActive != active
        voiceActive = active
        playbackActive = active
        if active {
            silentIdle = false
        } else if currentDraft.isEmpty {
            silentIdle = true
            userPeekExpanded = false
        }
        if changed || !active {
            onStateChange?()
        }
    }

    func setPlaybackActive(_ active: Bool) {
        guard playbackActive != active || (!active && !silentIdle) else { return }
        playbackActive = active
        if active {
            silentIdle = false
        } else {
            voiceActive = false
            speechDisplayHoldTask?.cancel()
            speechDisplayHoldTask = nil
            speechDisplayActive = false
            silentIdle = true
            userPeekExpanded = false
        }
        onStateChange?()
    }

    private func scheduleSpeechDisplayHold() {
        speechDisplayHoldTask?.cancel()
        speechDisplayHoldTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(4500)) }
            catch { return }
            guard !Task.isCancelled, let self, self.currentDraft.isEmpty else { return }
            self.speechDisplayActive = false
            self.speechDisplayHoldTask = nil
            self.onStateChange?()
        }
    }

    func setHoldExpanded(_ hold: Bool) {
        guard holdExpandedWhileHovering != hold else { return }
        holdExpandedWhileHovering = hold
        onStateChange?()
    }

    func setEditingSpeaker(_ editing: Bool) {
        guard editingSpeaker != editing else { return }
        editingSpeaker = editing
        onStateChange?()
    }

    func expandFromPeek() {
        guard !retained.isEmpty else { return }
        userPeekExpanded = true
        onStateChange?()
    }

    func collapseToMascot() {
        userPeekExpanded = false
        silentIdle = true
        onStateChange?()
    }

    func show(_ message: String, persistent: Bool = false) {
        if persistent {
            persistentNotice = message
            onStateChange?()
            return
        }
        toast?.cancel()
        notice = message
        toast = Task {
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    func clearError() {
        guard persistentNotice != nil else { return }
        persistentNotice = nil
        onStateChange?()
    }

    func setSourceBadge(_ badge: CaptionSourceBadge?) {
        if sourceBadge != badge {
            sourceBadge = badge
        }
    }
}
