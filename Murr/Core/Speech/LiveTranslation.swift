@preconcurrency import Translation
import Foundation

struct TranslationOptions: Equatable, Sendable {
    var enabled: Bool
    var source: String = "auto"
    var target: String
}

private struct FinalTranslationJob: Sendable {
    let caption: Caption
    let storedOriginal: String
    let sourceKey: String
    let options: TranslationOptions
}

private struct DraftTranslationJob: Sendable {
    let session: UUID
    let rawText: String
    let cleanedText: String
    let sourceKey: String
    let target: String
    let mergesWithLast: Bool
    let generation: UInt64
}

private struct TranslationCacheKey: Hashable, Sendable {
    let sourceKey: String
    let target: String
    let text: String
}

actor LiveTranslation {
    private struct Worker {
        let id: UUID
        let task: Task<Void, Never>
        let wake: AsyncStream<Void>.Continuation
    }

    private var worker: Worker?
    private var options = TranslationOptions(enabled: false, target: "")
    private var revision = 0
    private var draftGeneration: UInt64 = 0
    private var pendingFinals: [FinalTranslationJob] = []
    private var pendingDraft: DraftTranslationJob?
    private var prewarmNeeded = false
    private var recentCache: [TranslationCacheKey: String] = [:]
    private var recentCacheOrder: [TranslationCacheKey] = []
    private var cancelInference: (() -> Void)?

    private let store: ArchiveStore
    private let event: @Sendable (UUID, String, String) async -> Void
    private let draftEvent: @Sendable (UUID, String, Bool) async -> Void
    private let notice: @Sendable (String) async -> Void

    init(
        store: ArchiveStore,
        event: @escaping @Sendable (UUID, String, String) async -> Void,
        draftEvent: @escaping @Sendable (UUID, String, Bool) async -> Void = { _, _, _ in },
        notice: @escaping @Sendable (String) async -> Void
    ) {
        self.store = store
        self.event = event
        self.draftEvent = draftEvent
        self.notice = notice
    }

    func configure(_ updated: TranslationOptions, revision: Int) {
        guard revision >= self.revision else { return }
        self.revision = revision
        let targetChanged = options.target != updated.target
        let enabledChanged = options.enabled != updated.enabled
        options = updated

        if !updated.enabled {
            pendingFinals.removeAll()
            pendingDraft = nil
            prewarmNeeded = false
            draftGeneration &+= 1
            if let id = worker?.id { cancel(id) }
            return
        }

        if targetChanged || enabledChanged {
            pendingDraft = nil
            draftGeneration &+= 1
            if targetChanged, let id = worker?.id {
                cancel(id)
            }
        }

        prewarmNeeded = true
        ensureWorker()
        worker?.wake.yield(())
    }

    func cachedTranslation(
        for rawText: String,
        cleanedText: String,
        sourceLanguage: String
    ) -> (text: String, target: String)? {
        guard options.enabled, let sourceKey = Self.canonicalSource(sourceLanguage, target: options.target) else {
            return nil
        }
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty,
           let hit = recentCache[TranslationCacheKey(sourceKey: sourceKey, target: options.target, text: trimmedRaw)] {
            return (hit, options.target)
        }
        if !cleanedText.isEmpty,
           let hit = recentCache[TranslationCacheKey(sourceKey: sourceKey, target: options.target, text: cleanedText)] {
            return (hit, options.target)
        }
        return nil
    }

    func clearDraft() {
        pendingDraft = nil
        draftGeneration &+= 1
    }

    func submitDraft(
        rawText: String,
        cleanedText: String,
        sourceLanguage: String,
        session: UUID,
        mergesWithLast: Bool
    ) async {
        guard options.enabled,
              !cleanedText.isEmpty,
              let sourceKey = Self.canonicalSource(sourceLanguage, target: options.target) else {
            return
        }

        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = recentCache[TranslationCacheKey(sourceKey: sourceKey, target: options.target, text: trimmedRaw)]
            ?? recentCache[TranslationCacheKey(sourceKey: sourceKey, target: options.target, text: cleanedText)] {
            await draftEvent(session, hit, mergesWithLast)
            return
        }

        draftGeneration &+= 1
        pendingDraft = DraftTranslationJob(
            session: session,
            rawText: trimmedRaw.isEmpty ? cleanedText : trimmedRaw,
            cleanedText: cleanedText,
            sourceKey: sourceKey,
            target: options.target,
            mergesWithLast: mergesWithLast,
            generation: draftGeneration
        )
        ensureWorker()
        worker?.wake.yield(())
    }

    func submit(_ caption: Caption, cleanedOriginal: String? = nil) async {
        guard options.enabled,
              let sourceKey = Self.canonicalSource(caption.sourceLanguage, target: options.target) else {
            return
        }
        let storedOriginal = cleanedOriginal ?? CaptionFormatting.clean(caption.original)
        guard !storedOriginal.isEmpty else { return }

        let trimmedRaw = caption.original.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = recentCache[TranslationCacheKey(sourceKey: sourceKey, target: options.target, text: trimmedRaw)]
            ?? recentCache[TranslationCacheKey(sourceKey: sourceKey, target: options.target, text: storedOriginal)] {
            await event(caption.id, hit, options.target)
            try? await store.setTranslation(hit, target: options.target, for: caption.id, original: storedOriginal)
            return
        }

        let job = FinalTranslationJob(
            caption: caption,
            storedOriginal: storedOriginal,
            sourceKey: sourceKey,
            options: options
        )
        if let existingIndex = pendingFinals.firstIndex(where: { $0.caption.id == caption.id }) {
            pendingFinals[existingIndex] = job
        } else if pendingFinals.count >= 24 {
            pendingFinals.removeFirst()
            pendingFinals.append(job)
            await notice("Translation is behind. Some captions will remain in the original language.")
        } else {
            pendingFinals.append(job)
        }

        ensureWorker()
        worker?.wake.yield(())
    }

    func finish() async {
        pendingDraft = nil
        prewarmNeeded = false
        guard let worker else { return }
        worker.wake.yield(())
        worker.wake.finish()
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            cancel(worker.id)
        }
        await worker.task.value
        deadline.cancel()
        if self.worker?.id == worker.id {
            self.worker = nil
        }
    }

    private func ensureWorker() {
        guard worker == nil else { return }
        let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        let task = Task { await process(signal.stream, worker: id) }
        worker = Worker(id: id, task: task, wake: signal.continuation)
    }

    private func cancel(_ id: UUID) {
        guard let worker, worker.id == id else { return }
        cancelInference?()
        cancelInference = nil
        worker.wake.finish()
        worker.task.cancel()
        self.worker = nil
    }

    private static func canonicalSource(_ raw: String, target: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "auto", trimmed != "und" else { return nil }
        let sourceBase = LanguageChoice.base(trimmed)
        let targetBase = LanguageChoice.base(target)
        guard sourceBase != targetBase else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.contains("hant") {
            return "zh-TW"
        }
        if sourceBase == "yue" {
            return "yue-HK"
        }
        return sourceBase
    }

    private func storeCache(sourceKey: String, target: String, rawText: String, cleanedText: String, translated: String) {
        for keyText in [rawText, cleanedText] where !keyText.isEmpty {
            let key = TranslationCacheKey(sourceKey: sourceKey, target: target, text: keyText)
            if recentCache[key] == nil {
                recentCacheOrder.append(key)
                if recentCacheOrder.count > 96 {
                    let evicted = recentCacheOrder.removeFirst()
                    recentCache.removeValue(forKey: evicted)
                }
            }
            recentCache[key] = translated
        }
    }

    private func takeNextFinalBatch() -> [FinalTranslationJob] {
        guard !pendingFinals.isEmpty else { return [] }
        let first = pendingFinals.removeFirst()
        var batch = [first]
        var index = 0
        while index < pendingFinals.count, batch.count < 8 {
            if pendingFinals[index].sourceKey == first.sourceKey,
               pendingFinals[index].options.target == first.options.target {
                batch.append(pendingFinals.remove(at: index))
            } else {
                index += 1
            }
        }
        return batch
    }

    private func process(_ wake: AsyncStream<Void>, worker id: UUID) async {
        guard #available(macOS 26.0, *) else {
            for await _ in wake {
                guard !pendingFinals.isEmpty else { continue }
                pendingFinals.removeAll()
                await notice("Live offline translation requires macOS 26 or later.")
                return
            }
            return
        }
        await runLoop(wake, worker: id)
    }

    @available(macOS 26.0, *)
    private func runLoop(_ wake: AsyncStream<Void>, worker id: UUID) async {
        let availability = LanguageAvailability()
        var availabilityCache: [String: LanguageAvailability.Status] = [:]
        var sessions: [String: TranslationSession] = [:]
        var warned: Set<String> = []

        for await _ in wake {
            while !Task.isCancelled, self.worker?.id == id {
                if !pendingFinals.isEmpty {
                    let batch = takeNextFinalBatch()
                    await translateFinalBatch(
                        batch,
                        worker: id,
                        availability: availability,
                        availabilityCache: &availabilityCache,
                        sessions: &sessions,
                        warned: &warned
                    )
                    continue
                }

                if let draft = pendingDraft {
                    pendingDraft = nil
                    await translateDraftJob(
                        draft,
                        worker: id,
                        availability: availability,
                        availabilityCache: &availabilityCache,
                        sessions: &sessions
                    )
                    continue
                }

                if prewarmNeeded {
                    prewarmNeeded = false
                    await prewarmSessions(
                        for: options,
                        availability: availability,
                        availabilityCache: &availabilityCache,
                        sessions: &sessions
                    )
                    continue
                }

                break
            }
        }

        // Drain any finals remaining when finish() closes the stream
        while !Task.isCancelled, !pendingFinals.isEmpty {
            let batch = takeNextFinalBatch()
            await translateFinalBatch(
                batch,
                worker: id,
                availability: availability,
                availabilityCache: &availabilityCache,
                sessions: &sessions,
                warned: &warned
            )
        }
    }

    @available(macOS 26.0, *)
    private func resolveSession(
        sourceKey: String,
        target: String,
        availability: LanguageAvailability,
        availabilityCache: inout [String: LanguageAvailability.Status],
        sessions: inout [String: TranslationSession]
    ) async throws -> TranslationSession {
        let pairKey = "\(sourceKey)|\(target)"
        if let existing = sessions[pairKey] {
            return existing
        }

        let source = Locale.Language(identifier: sourceKey)
        let targetLang = Locale.Language(identifier: target)
        let status: LanguageAvailability.Status
        if let cachedStatus = availabilityCache[pairKey] {
            status = cachedStatus
        } else {
            let fetched = await availability.status(from: source, to: targetLang)
            if fetched == .installed {
                availabilityCache[pairKey] = fetched
            }
            status = fetched
        }

        switch status {
        case .installed:
            let session = TranslationSession(installedSource: source, target: targetLang)
            sessions[pairKey] = session
            return session
        case .supported:
            throw MurrError("Download this translation pair in Models.")
        default:
            throw MurrError("Apple Translation does not support this language pair.")
        }
    }

    @available(macOS 26.0, *)
    private func prewarmSessions(
        for current: TranslationOptions,
        availability: LanguageAvailability,
        availabilityCache: inout [String: LanguageAvailability.Status],
        sessions: inout [String: TranslationSession]
    ) async {
        let candidates: [String]
        if current.source != "auto", let explicit = Self.canonicalSource(current.source, target: current.target) {
            candidates = [explicit]
        } else {
            let targetBase = LanguageChoice.base(current.target)
            candidates = ["en", "zh", "ja"].filter { $0 != targetBase }
        }

        for candidate in candidates {
            guard !Task.isCancelled, pendingFinals.isEmpty, pendingDraft == nil else { return }
            let pairKey = "\(candidate)|\(current.target)"
            if sessions[pairKey] != nil { break }
            do {
                let session = try await resolveSession(
                    sourceKey: candidate,
                    target: current.target,
                    availability: availability,
                    availabilityCache: &availabilityCache,
                    sessions: &sessions
                )
                try await session.prepareTranslation()
                break
            } catch {
                continue
            }
        }
    }

    @available(macOS 26.0, *)
    private func translateDraftJob(
        _ draft: DraftTranslationJob,
        worker id: UUID,
        availability: LanguageAvailability,
        availabilityCache: inout [String: LanguageAvailability.Status],
        sessions: inout [String: TranslationSession]
    ) async {
        if let cached = recentCache[TranslationCacheKey(sourceKey: draft.sourceKey, target: draft.target, text: draft.rawText)]
            ?? recentCache[TranslationCacheKey(sourceKey: draft.sourceKey, target: draft.target, text: draft.cleanedText)] {
            if draft.generation == draftGeneration {
                await draftEvent(draft.session, cached, draft.mergesWithLast)
            }
            return
        }

        do {
            try Task.checkCancellation()
            let session = try await resolveSession(
                sourceKey: draft.sourceKey,
                target: draft.target,
                availability: availability,
                availabilityCache: &availabilityCache,
                sessions: &sessions
            )
            try Task.checkCancellation()
            cancelInference = { session.cancel() }
            defer {
                if self.worker?.id == id { cancelInference = nil }
            }
            let rawTranslated = try await session.translate(draft.rawText).targetText
            let cleanedTranslated = CaptionFormatting.clean(rawTranslated)
            guard !cleanedTranslated.isEmpty else { return }

            storeCache(
                sourceKey: draft.sourceKey,
                target: draft.target,
                rawText: draft.rawText,
                cleanedText: draft.cleanedText,
                translated: cleanedTranslated
            )
            if !Task.isCancelled, draft.generation == draftGeneration {
                await draftEvent(draft.session, cleanedTranslated, draft.mergesWithLast)
            }
        } catch {
            // Silently ignore transient draft errors (e.g. unsupported short noise language);
            // final captions handle user-facing error notices cleanly.
        }
    }

    @available(macOS 26.0, *)
    private func translateFinalBatch(
        _ batch: [FinalTranslationJob],
        worker id: UUID,
        availability: LanguageAvailability,
        availabilityCache: inout [String: LanguageAvailability.Status],
        sessions: inout [String: TranslationSession],
        warned: inout Set<String>
    ) async {
        guard let first = batch.first else { return }
        let pairKey = "\(first.sourceKey)/\(first.options.target)"

        do {
            try Task.checkCancellation()
            let session = try await resolveSession(
                sourceKey: first.sourceKey,
                target: first.options.target,
                availability: availability,
                availabilityCache: &availabilityCache,
                sessions: &sessions
            )
            try Task.checkCancellation()
            cancelInference = { session.cancel() }
            defer {
                if self.worker?.id == id { cancelInference = nil }
            }

            if batch.count == 1 {
                let job = first
                let trimmedRaw = job.caption.original.trimmingCharacters(in: .whitespacesAndNewlines)
                let text: String
                if let hit = recentCache[TranslationCacheKey(sourceKey: job.sourceKey, target: job.options.target, text: trimmedRaw)]
                    ?? recentCache[TranslationCacheKey(sourceKey: job.sourceKey, target: job.options.target, text: job.storedOriginal)] {
                    text = hit
                } else {
                    let rawTranslated = try await session.translate(job.caption.original).targetText
                    text = CaptionFormatting.clean(rawTranslated)
                    if !text.isEmpty {
                        storeCache(
                            sourceKey: job.sourceKey,
                            target: job.options.target,
                            rawText: trimmedRaw,
                            cleanedText: job.storedOriginal,
                            translated: text
                        )
                    }
                }
                guard !text.isEmpty else { return }
                try Task.checkCancellation()
                await event(job.caption.id, text, job.options.target)
                try await store.setTranslation(text, target: job.options.target, for: job.caption.id, original: job.storedOriginal)
                warned.remove(pairKey)
            } else {
                var uncachedJobs: [FinalTranslationJob] = []
                var requests: [TranslationSession.Request] = []

                for job in batch {
                    let trimmedRaw = job.caption.original.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let hit = recentCache[TranslationCacheKey(sourceKey: job.sourceKey, target: job.options.target, text: trimmedRaw)]
                        ?? recentCache[TranslationCacheKey(sourceKey: job.sourceKey, target: job.options.target, text: job.storedOriginal)] {
                        await event(job.caption.id, hit, job.options.target)
                        try? await store.setTranslation(hit, target: job.options.target, for: job.caption.id, original: job.storedOriginal)
                    } else {
                        let idx = uncachedJobs.count
                        uncachedJobs.append(job)
                        requests.append(TranslationSession.Request(sourceText: job.caption.original, clientIdentifier: "\(idx)"))
                    }
                }

                if !requests.isEmpty {
                    let responses = try await session.translations(from: requests)
                    for response in responses {
                        guard let idStr = response.clientIdentifier,
                              let idx = Int(idStr),
                              uncachedJobs.indices.contains(idx) else { continue }
                        let job = uncachedJobs[idx]
                        let trimmedRaw = job.caption.original.trimmingCharacters(in: .whitespacesAndNewlines)
                        let text = CaptionFormatting.clean(response.targetText)
                        guard !text.isEmpty else { continue }
                        storeCache(
                            sourceKey: job.sourceKey,
                            target: job.options.target,
                            rawText: trimmedRaw,
                            cleanedText: job.storedOriginal,
                            translated: text
                        )
                        try Task.checkCancellation()
                        await event(job.caption.id, text, job.options.target)
                        try await store.setTranslation(text, target: job.options.target, for: job.caption.id, original: job.storedOriginal)
                    }
                }
                warned.remove(pairKey)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if warned.insert(pairKey).inserted {
                await notice(error.localizedDescription)
            }
        }
    }
}
