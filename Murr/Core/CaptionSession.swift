import Foundation
import OSLog

enum SessionUpdate: Sendable {
    case draft(UUID, String, Bool)
    case caption(UUID, Caption)
    case replaceCaption(UUID, Caption)
    case renameSpeaker(UUID, String, String)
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
    private var voiceprint: VoiceprintMatcher?
    private var neuralVad: SileroVadDetector?
    private var audioWindow = AudioWindowBuffer()
    private var savedSpeakerCounts: [UUID: [String: Int]] = [:]
    private var segments: [Segment]
    private var silenceMonitor = VoiceGate()
    private var hasReportedOverflow = false
    private var latestTime = 0.0
    private var lastSpeechArchive: UUID?
    private var lastSpeechTrack: CaptureTrack?
    private var lastVoicedTrack: CaptureTrack?
    private var lastCaption: (segmentID: UUID, display: Caption, raw: String)?
    private var draftState: (hasDraft: Bool, mergeTargetID: UUID?) = (false, nil)
    private var finished = false

    init(store: ArchiveStore, translator: LiveTranslation, entry: ArchiveEntry,
         voiceprint: VoiceprintMatcher? = nil,
         neuralVad: SileroVadDetector? = nil,
         microphoneNoiseThresholdRMS: Float = VoiceGate.rms(fromDecibels: VoiceGate.defaultMicrophoneThresholdDB),
         update: @escaping @Sendable (SessionUpdate) async -> Void) {
        self.store = store
        self.translator = translator
        self.voiceprint = voiceprint
        self.neuralVad = neuralVad
        self.silenceMonitor = VoiceGate(microphoneMinimumRMS: microphoneNoiseThresholdRMS)
        self.update = update
        self.segments = [Segment(entry: entry, offset: 0)]
    }

    func setMicrophoneNoiseThreshold(_ rms: Float) {
        silenceMonitor.microphoneMinimumRMS = rms
    }

    func setNeuralVad(_ detector: SileroVadDetector?) {
        neuralVad = detector
    }

    func setVoiceprint(_ matcher: VoiceprintMatcher?) {
        voiceprint = matcher
        if matcher == nil {
            audioWindow = AudioWindowBuffer()
        }
    }

    func updateVoiceprintLibraryIfActive(_ library: VoiceprintLibrary) -> Bool {
        guard let voiceprint else { return false }
        voiceprint.updateLibrary(library)
        return true
    }

    func renameSpeaker(from oldLabel: String, to newLabel: String, updatedLibrary: VoiceprintLibrary?) {
        voiceprint?.applySpeakerRename(from: oldLabel, to: newLabel, updatedLibrary: updatedLibrary)
        if var last = lastCaption, last.display.speaker == oldLabel {
            last.display.speaker = newLabel
            lastCaption = last
        }
    }

    func split(_ entry: ArchiveEntry, at offset: Double) async throws {
        guard let previous = segments.last else { return }
        lastCaption = nil
        draftState = (false, nil)
        voiceprint?.resetSession()
        neuralVad?.reset()
        segments[segments.count - 1].entry.ended = entry.started
        segments.append(Segment(entry: entry, offset: offset))
        try await store.finish(previous.entry.id, at: entry.started)
    }

    func finish() async throws {
        finished = true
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
        if voiceprint != nil {
            audioWindow.append(start: frame.time, samples: frame.samples)
        }
        let vadDetected: Bool? = frame.track == .microphone ? neuralVad?.process(frame.samples) : nil
        var (voice, changed) = silenceMonitor.process(frame, neuralVadDetected: vadDetected)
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
                   CaptionFormatting.canMerge(previous.display.original, with: text) {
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
            let draftRaw = (mergesWithLast ? lastCaption.map { $0.raw + " " } : nil) ?? ""
            let draftClean = (mergesWithLast ? lastCaption.map { $0.display.original + " " } : nil) ?? ""
            await translator.submitDraft(
                rawText: draftRaw + caption.original,
                cleanedText: draftClean + text,
                sourceLanguage: caption.sourceLanguage,
                session: segment.entry.id,
                mergesWithLast: mergesWithLast
            )

            if !finished,
               let saved = segments.firstIndex(where: { $0.entry.id == segment.entry.id }),
               segments[saved].entry.ended == nil,
               relative.end >= (segments[saved].checkpointEnd ?? -.infinity) + 0.75 {
                try await store.checkpoint(relative, in: segments[saved].entry)
                if !finished, let current = segments.firstIndex(where: { $0.entry.id == segment.entry.id }) {
                    segments[current].checkpointEnd = relative.end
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
            guard let index = segments.lastIndex(where: { $0.offset <= caption.start }) else { return }
            let segment = segments[index]
            guard cleaned.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else {
                if segment.checkpointEnd != nil {
                    try await store.discardCheckpoint(in: segment.entry.id)
                    if let saved = segments.firstIndex(where: { $0.entry.id == segment.entry.id }) {
                        segments[saved].checkpointEnd = nil
                    }
                }
                return
            }
            var rawRelative = relativeCaption(caption, in: segment)
            var capturedEmbeddings: (label: String, vectors: [[Float]], revision: Int)?
            var promotedCluster: (from: String, to: String)?
            if let voiceprint {
                let pcm = audioWindow.slice(from: caption.start, to: caption.end)
                var identification = voiceprint.identify(samples: pcm, startTime: rawRelative.start, endTime: rawRelative.end)
                if identification == nil,
                   let previous = lastCaption,
                   previous.segmentID == segment.entry.id,
                   previous.display.speaker == nil,
                   rawRelative.start - previous.display.end <= 1.2 {
                    let combinedStart = max(caption.end - 8.0, segment.offset + previous.display.start)
                    let combinedPCM = audioWindow.slice(from: combinedStart, to: caption.end)
                    identification = voiceprint.identify(
                        samples: combinedPCM,
                        startTime: max(0, combinedStart - segment.offset),
                        endTime: rawRelative.end
                    )
                }
                if let detected = identification {
                    rawRelative.speaker = detected.label
                    capturedEmbeddings = (detected.label, detected.clusterEmbeddings, detected.revision)
                    if let promotedFrom = detected.promotedFrom, promotedFrom != detected.label {
                        promotedCluster = (promotedFrom, detected.label)
                        if var last = lastCaption, last.segmentID == segment.entry.id, last.display.speaker == promotedFrom {
                            last.display.speaker = detected.label
                            lastCaption = last
                        }
                    }
                } else if let previous = lastCaption,
                          previous.segmentID == segment.entry.id,
                          rawRelative.start - previous.display.end <= 0.85 {
                    rawRelative.speaker = previous.display.speaker
                }
            }

            if let promoted = promotedCluster {
                try? await store.renameSpeaker(from: promoted.from, to: promoted.to, in: segment.entry.id)
                savedSpeakerCounts[segment.entry.id]?.removeValue(forKey: promoted.from)
                await update(.renameSpeaker(segment.entry.id, promoted.from, promoted.to))
            }

            let mergePrevious: (segmentID: UUID, display: Caption, raw: String)?
            if let previous = lastCaption,
               previous.segmentID == segment.entry.id,
               LanguageChoice.base(previous.display.sourceLanguage) == LanguageChoice.base(rawRelative.sourceLanguage),
               (previous.display.speaker == nil || rawRelative.speaker == nil || previous.display.speaker == rawRelative.speaker),
               rawRelative.start - previous.display.end <= 2.0 {
                let allowed = priorDraft.hasDraft
                    ? (priorDraft.mergeTargetID == previous.display.id
                       && CaptionFormatting.visualLength(previous.display.original) + 1 + CaptionFormatting.visualLength(cleaned) <= 72)
                    : CaptionFormatting.canMerge(previous.display.original, with: cleaned)
                mergePrevious = allowed ? previous : nil
            } else {
                mergePrevious = nil
            }

            var display: Caption
            let rawText: String
            if let previous = mergePrevious {
                display = previous.display
                display.end = max(previous.display.end, rawRelative.end)
                display.original = previous.display.original + " " + cleaned
                if display.speaker == nil { display.speaker = rawRelative.speaker }
                rawText = previous.raw + " " + rawRelative.original
            } else {
                display = rawRelative
                display.original = cleaned
                rawText = rawRelative.original
            }

            let cached = await translator.cachedTranslation(
                for: rawText,
                cleanedText: display.original,
                sourceLanguage: rawRelative.sourceLanguage
            )
            display.translation = cached?.text
            display.targetLanguage = cached?.target
            var rawForTranslation = display
            rawForTranslation.original = rawText

            if mergePrevious != nil {
                try await store.replace(display, in: segment.entry)
            } else {
                try await store.append(display, to: segment.entry)
            }
            if let captured = capturedEmbeddings, !captured.vectors.isEmpty {
                let previousRevision = savedSpeakerCounts[segment.entry.id]?[captured.label] ?? -1
                if captured.revision > previousRevision {
                    try? await store.saveSpeakerEmbeddings(captured.vectors, label: captured.label, in: segment.entry.id)
                    savedSpeakerCounts[segment.entry.id, default: [:]][captured.label] = captured.revision
                }
            }
            if let savedIndex = segments.firstIndex(where: { $0.entry.id == segment.entry.id }),
               segment.entry.ended == nil, let ended = segments[savedIndex].entry.ended {
                try await store.finish(segment.entry.id, at: ended)
            }
            if segments.last?.entry.id == segment.entry.id {
                lastCaption = (segment.entry.id, display, rawText)
            }
            await update(mergePrevious != nil ? .replaceCaption(segment.entry.id, display) : .caption(segment.entry.id, display))
            if cached == nil {
                await translator.submit(rawForTranslation, cleanedOriginal: display.original)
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
