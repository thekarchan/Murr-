import Foundation
import OSLog

enum SessionUpdate: Sendable {
    case draft(UUID, String, Bool)
    case caption(UUID, Caption)
    case replaceCaption(UUID, Caption)
    case activeTrack
    case voice(Bool)
    case notice(String)
    case captureChanged(CaptureTrack)
    case failure(String)
}

actor CaptionSession {
    private struct Segment {
        var entry: ArchiveEntry
        let offset: Double
        var checkpointEnd: Double?
    }

    private let store: ArchiveStore
    private let translator: LiveTranslation
    private let update: @Sendable (SessionUpdate) async -> Void
    private var segments: [Segment]
    private var silenceMonitor = VoiceGate()
    private var hasReportedOverflow = false
    private var latestTime = 0.0
    private var lastSpeechArchive: UUID?
    private var lastSpeechTrack: CaptureTrack?
    private var lastVoicedTrack: CaptureTrack?
    private var lastCaption: (segmentID: UUID, display: Caption, raw: String)?
    private var draftState: (hasDraft: Bool, mergeTargetID: UUID?) = (false, nil)

    init(store: ArchiveStore, translator: LiveTranslation, entry: ArchiveEntry,
         update: @escaping @Sendable (SessionUpdate) async -> Void) {
        self.store = store
        self.translator = translator
        self.update = update
        self.segments = [Segment(entry: entry, offset: 0)]
    }

    func split(_ entry: ArchiveEntry, at offset: Double) async throws {
        guard let previous = segments.last else { return }
        lastCaption = nil
        draftState = (false, nil)
        segments[segments.count - 1].entry.ended = entry.started
        segments.append(Segment(entry: entry, offset: offset))
        try await store.finish(previous.entry.id, at: entry.started)
    }

    func finish() async throws {
        if let last = segments.last {
            try await store.finish(last.entry.id, at: last.entry.started.addingTimeInterval(max(0, latestTime - last.offset)))
        }
        for segment in segments where segment.checkpointEnd != nil {
            try await store.discardCheckpoint(in: segment.entry.id)
        }
    }

    func run(capture: AsyncStream<CaptureEvent>, setup: RecognitionSetup, lowLatency: Bool) async {
        let speech = AsyncStream<SpeechFrame>.makeStream(bufferingPolicy: .bufferingOldest(200))
        let worker = Task { [weak self] in
            guard let self else { return }
            do {
                try await SpeechRecognizer.run(setup, lowLatency: lowLatency, frames: speech.stream) { event in
                    try await self.accept(event)
                }
            } catch is CancellationError {
            } catch {
                await self.update(.failure(error.localizedDescription))
            }
        }
        for await event in capture {
            if Task.isCancelled { break }
            switch event {
            case .frame(let frame):
                await feed(frame, to: speech.continuation)
            case .overflow:
                await reportOverflow()
            case .inputChanged(let track):
                await update(.captureChanged(track))
            }
        }
        speech.continuation.finish()
        await worker.value
    }

    private func feed(_ frame: AudioFrame, to output: AsyncStream<SpeechFrame>.Continuation) async {
        latestTime = max(latestTime, frame.time + frame.duration)
        var (voice, changed) = silenceMonitor.process(frame)
        let archive = segments.last(where: { $0.offset <= frame.time })?.entry.id
        let switchedArchive = lastSpeechArchive != nil && lastSpeechArchive != archive
        let switchedTrack = lastSpeechTrack != nil && lastSpeechTrack != frame.track
        voice.beginsArchive = switchedArchive || switchedTrack
        if case .dropped = output.yield(voice) {
            await reportOverflow()
        } else {
            lastSpeechArchive = archive
            lastSpeechTrack = frame.track
            if voice.voiced, lastVoicedTrack != frame.track {
                lastVoicedTrack = frame.track
                await update(.activeTrack)
            }
        }
        if let changed { await update(.voice(changed)) }
    }

    private func accept(_ event: RecognitionEvent) async throws {
        switch event {
        case .draft(let caption):
            guard let index = segments.lastIndex(where: { $0.offset <= caption.start }) else { return }
            let segment = segments[index]
            let cleaned = CaptionFormatting.clean(caption.original)
            let text = cleaned.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) ? cleaned : ""
            guard !text.isEmpty else {
                draftState = (false, nil)
                await translator.clearDraft()
                await update(.draft(segment.entry.id, "", false))
                return
            }
            var cleanedDraft = caption
            cleanedDraft.original = text
            let relative = relativeCaption(cleanedDraft, in: segment)

            if !draftState.hasDraft {
                if let previous = lastCaption,
                   previous.segmentID == segment.entry.id,
                   LanguageChoice.base(previous.display.sourceLanguage) == LanguageChoice.base(relative.sourceLanguage),
                   relative.start - previous.display.end <= 2.0,
                   CaptionFormatting.visualLength(previous.display.original) <= 24,
                   CaptionFormatting.visualLength(previous.display.original) + 1 + CaptionFormatting.visualLength(text) <= 72 {
                    draftState = (true, previous.display.id)
                } else {
                    draftState = (true, nil)
                }
            } else if let targetID = draftState.mergeTargetID,
                      let previous = lastCaption,
                      previous.display.id == targetID {
                let combined = CaptionFormatting.visualLength(previous.display.original) + 1 + CaptionFormatting.visualLength(text)
                if combined > 72 {
                    draftState.mergeTargetID = nil
                }
            }

            let mergesWithLast = draftState.mergeTargetID != nil && draftState.mergeTargetID == lastCaption?.display.id
            await update(.draft(segment.entry.id, text, mergesWithLast))
            if mergesWithLast, let previous = lastCaption {
                await translator.submitDraft(
                    rawText: previous.raw + " " + caption.original,
                    cleanedText: previous.display.original + " " + text,
                    sourceLanguage: caption.sourceLanguage,
                    session: segment.entry.id,
                    mergesWithLast: true
                )
            } else {
                await translator.submitDraft(
                    rawText: caption.original,
                    cleanedText: text,
                    sourceLanguage: caption.sourceLanguage,
                    session: segment.entry.id,
                    mergesWithLast: false
                )
            }

            if relative.end >= (segment.checkpointEnd ?? -.infinity) + 0.75 {
                try await store.checkpoint(relative, in: segment.entry)
                if let saved = segments.firstIndex(where: { $0.entry.id == segment.entry.id }) {
                    segments[saved].checkpointEnd = relative.end
                }
            }
        case .clearDraft(let time, let finished):
            await translator.clearDraft()
            guard let index = segments.lastIndex(where: { $0.offset <= time }) else { return }
            let segment = segments[index]
            if finished, segment.checkpointEnd != nil {
                try await store.discardCheckpoint(in: segment.entry.id)
                if let saved = segments.firstIndex(where: { $0.entry.id == segment.entry.id }) {
                    segments[saved].checkpointEnd = nil
                }
            }
            draftState = (false, nil)
            await update(.draft(segment.entry.id, "", false))
        case .final(let caption):
            await translator.clearDraft()
            let priorDraft = draftState
            draftState = (false, nil)
            let cleaned = CaptionFormatting.clean(caption.original)
            guard cleaned.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return }
            guard let index = segments.lastIndex(where: { $0.offset <= caption.start }) else { return }
            let segment = segments[index]
            let rawRelative = relativeCaption(caption, in: segment)

            let shouldMerge: Bool
            if let previous = lastCaption,
               previous.segmentID == segment.entry.id,
               LanguageChoice.base(previous.display.sourceLanguage) == LanguageChoice.base(rawRelative.sourceLanguage),
               rawRelative.start - previous.display.end <= 2.0 {
                if priorDraft.hasDraft {
                    let combined = CaptionFormatting.visualLength(previous.display.original) + 1 + CaptionFormatting.visualLength(cleaned)
                    shouldMerge = priorDraft.mergeTargetID == previous.display.id && combined <= 72
                } else {
                    shouldMerge = CaptionFormatting.canMerge(previous.display.original, with: cleaned)
                }
            } else {
                shouldMerge = false
            }

            if shouldMerge, let previous = lastCaption {
                var mergedDisplay = previous.display
                mergedDisplay.end = max(previous.display.end, rawRelative.end)
                mergedDisplay.original = previous.display.original + " " + cleaned
                let mergedRawText = previous.raw + " " + rawRelative.original
                let cached = await translator.cachedTranslation(
                    for: mergedRawText,
                    cleanedText: mergedDisplay.original,
                    sourceLanguage: rawRelative.sourceLanguage
                )
                mergedDisplay.translation = cached?.text
                mergedDisplay.targetLanguage = cached?.target
                var mergedRaw = mergedDisplay
                mergedRaw.original = mergedRawText
                try await store.replace(mergedDisplay, in: segment.entry)
                if let savedIndex = segments.firstIndex(where: { $0.entry.id == segment.entry.id }),
                   segment.entry.ended == nil, let ended = segments[savedIndex].entry.ended {
                    try await store.finish(segment.entry.id, at: ended)
                }
                lastCaption = (segment.entry.id, mergedDisplay, mergedRawText)
                await update(.replaceCaption(segment.entry.id, mergedDisplay))
                if cached == nil {
                    await translator.submit(mergedRaw, cleanedOriginal: mergedDisplay.original)
                }
                try await retire(before: caption.start)
                return
            }

            var displayRelative = rawRelative
            displayRelative.original = cleaned
            let cached = await translator.cachedTranslation(
                for: rawRelative.original,
                cleanedText: cleaned,
                sourceLanguage: rawRelative.sourceLanguage
            )
            displayRelative.translation = cached?.text
            displayRelative.targetLanguage = cached?.target
            try await store.append(displayRelative, to: segment.entry)
            if let savedIndex = segments.firstIndex(where: { $0.entry.id == segment.entry.id }),
               segment.entry.ended == nil, let ended = segments[savedIndex].entry.ended {
                try await store.finish(segment.entry.id, at: ended)
            }
            lastCaption = (segment.entry.id, displayRelative, rawRelative.original)
            await update(.caption(segment.entry.id, displayRelative))
            if cached == nil {
                await translator.submit(rawRelative, cleanedOriginal: cleaned)
            }
            try await retire(before: caption.start)
        }
    }

    private func relativeCaption(_ caption: Caption, in segment: Segment) -> Caption {
        var relative = caption
        relative.start = max(0, caption.start - segment.offset)
        relative.end = max(relative.start, caption.end - segment.offset)
        return relative
    }

    private func retire(before time: Double) async throws {
        while segments.count > 1, segments[1].offset < time - 12 {
            let finished = segments.removeFirst()
            if finished.checkpointEnd != nil { try await store.discardCheckpoint(in: finished.entry.id) }
        }
    }

    private func reportOverflow() async {
        guard !hasReportedOverflow else { return }
        hasReportedOverflow = true
        await update(.notice("Audio dropped because recognition fell behind. Try a lighter model."))
    }
}
