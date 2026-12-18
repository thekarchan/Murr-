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

@available(macOS 26.0, *)
private struct TranslationSessionPool {
    let availability = LanguageAvailability()
    var availabilityCache: [String: LanguageAvailability.Status] = [:]
    var sessions: [String: TranslationSession] = [:]
    var warned: Set<String> = []

    mutating func resolve(sourceKey: String, target: String) async throws -> TranslationSession {
        let pairKey = "\(sourceKey)|\(target)"
        if let existing = sessions[pairKey] { return existing }

        let source = Locale.Language(identifier: sourceKey)
        let targetLang = Locale.Language(identifier: target)
        let status: LanguageAvailability.Status
        if let cached = availabilityCache[pairKey] {
            status = cached
        } else {
            let fetched = await availability.status(from: source, to: targetLang)
            if fetched == .installed { availabilityCache[pairKey] = fetched }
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
            if targetChanged {
                pendingFinals.removeAll()
                if let id = worker?.id { cancel(id) }
            }
        }

        prewarmNeeded = true
        ensureWorker()
        worker?.wake.yield(())
    }

    func cachedTranslation(for rawText: String, cleanedText: String, sourceLanguage: String) -> (text: String, target: String)? {
        guard options.enabled, let sourceKey = Self.canonicalSource(sourceLanguage, target: options.target) else { return nil }
        guard let hit = lookupCache(sourceKey: sourceKey, target: options.target, rawText: rawText, cleanedText: cleanedText) else {
            return nil
        }
        return (hit, options.target)
    }

    func clearDraft() {
        pendingDraft = nil
        draftGeneration &+= 1
    }

    func submitDraft(rawText: String, cleanedText: String, sourceLanguage: String, session: UUID, mergesWithLast: Bool) async {
        guard options.enabled, !cleanedText.isEmpty,
              let sourceKey = Self.canonicalSource(sourceLanguage, target: options.target) else { return }

        let target = options.target
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        draftGeneration &+= 1
        let generation = draftGeneration
        if let hit = lookupCache(sourceKey: sourceKey, target: target, rawText: trimmedRaw, cleanedText: cleanedText) {
            pendingDraft = nil
            await draftEvent(session, hit, mergesWithLast)
            return
        }

        pendingDraft = DraftTranslationJob(
            session: session,
            rawText: trimmedRaw.isEmpty ? cleanedText : trimmedRaw,
            cleanedText: cleanedText,
            sourceKey: sourceKey,
            target: target,
            mergesWithLast: mergesWithLast,
            generation: generation
        )
        ensureWorker()
        worker?.wake.yield(())
    }

    func submit(_ caption: Caption, cleanedOriginal: String? = nil) async {
        guard options.enabled,
              let sourceKey = Self.canonicalSource(caption.sourceLanguage, target: options.target) else { return }
        let storedOriginal = cleanedOriginal ?? CaptionFormatting.clean(caption.original)
        guard !storedOriginal.isEmpty else { return }

        let target = options.target
        if let hit = lookupCache(sourceKey: sourceKey, target: target, rawText: caption.original, cleanedText: storedOriginal) {
            await event(caption.id, hit, target)
            try? await store.setTranslation(hit, target: target, for: caption.id, original: storedOriginal)
            return
        }

        let job = FinalTranslationJob(caption: caption, storedOriginal: storedOriginal, sourceKey: sourceKey, options: options)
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
        if self.worker?.id == worker.id { self.worker = nil }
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
        if lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.contains("hant") { return "zh-TW" }
        return sourceBase == "yue" ? "yue-HK" : sourceBase
    }

    private func lookupCache(sourceKey: String, target: String, rawText: String, cleanedText: String) -> String? {
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty,
           let hit = recentCache[TranslationCacheKey(sourceKey: sourceKey, target: target, text: trimmedRaw)] {
            return hit
        }
        if !cleanedText.isEmpty, cleanedText != trimmedRaw,
           let hit = recentCache[TranslationCacheKey(sourceKey: sourceKey, target: target, text: cleanedText)] {
            return hit
        }
        return nil
    }

    private func insertCacheEntry(sourceKey: String, target: String, text: String, translated: String) {
        guard !text.isEmpty else { return }
        let key = TranslationCacheKey(sourceKey: sourceKey, target: target, text: text)
        if recentCache[key] == nil {
            recentCacheOrder.append(key)
            if recentCacheOrder.count > 96 {
                recentCache.removeValue(forKey: recentCacheOrder.removeFirst())
            }
        }
        recentCache[key] = translated
    }

    private func storeCache(sourceKey: String, target: String, rawText: String, cleanedText: String, translated: String) {
        insertCacheEntry(sourceKey: sourceKey, target: target, text: rawText, translated: translated)
        if cleanedText != rawText {
            insertCacheEntry(sourceKey: sourceKey, target: target, text: cleanedText, translated: translated)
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
        var pool = TranslationSessionPool()

        for await _ in wake {
            while !Task.isCancelled, self.worker?.id == id {
                if !pendingFinals.isEmpty {
                    await translateFinalBatch(takeNextFinalBatch(), worker: id, pool: &pool)
                    continue
                }
                if let draft = pendingDraft {
                    pendingDraft = nil
                    await translateDraftJob(draft, worker: id, pool: &pool)
                    continue
                }
                if prewarmNeeded {
                    prewarmNeeded = false
                    await prewarmSessions(for: options, pool: &pool)
                    continue
                }
                break
            }
        }

        while !Task.isCancelled, self.worker?.id == id, !pendingFinals.isEmpty {
            await translateFinalBatch(takeNextFinalBatch(), worker: id, pool: &pool)
        }
    }

    @available(macOS 26.0, *)
    private func prewarmSessions(for current: TranslationOptions, pool: inout TranslationSessionPool) async {
        let candidates: [String]
        if current.source != "auto", let explicit = Self.canonicalSource(current.source, target: current.target) {
            candidates = [explicit]
        } else {
            let targetBase = LanguageChoice.base(current.target)
            candidates = ["en", "zh", "ja"].filter { $0 != targetBase }
        }
        for candidate in candidates {
            guard !Task.isCancelled, pendingFinals.isEmpty, pendingDraft == nil else { return }
            if pool.sessions["\(candidate)|\(current.target)"] != nil { break }
            do {
                let session = try await pool.resolve(sourceKey: candidate, target: current.target)
                try await session.prepareTranslation()
                break
            } catch {
                continue
            }
        }
    }

    @available(macOS 26.0, *)
    private func translateDraftJob(_ draft: DraftTranslationJob, worker id: UUID, pool: inout TranslationSessionPool) async {
        if let cached = lookupCache(sourceKey: draft.sourceKey, target: draft.target, rawText: draft.rawText, cleanedText: draft.cleanedText) {
            if draft.generation == draftGeneration {
                await draftEvent(draft.session, cached, draft.mergesWithLast)
            }
            return
        }
        do {
            try Task.checkCancellation()
            let session = try await pool.resolve(sourceKey: draft.sourceKey, target: draft.target)
            try Task.checkCancellation()
            cancelInference = { session.cancel() }
            defer { if self.worker?.id == id { cancelInference = nil } }
            let cleanedTranslated = CaptionFormatting.clean(try await session.translate(draft.rawText).targetText)
            guard !cleanedTranslated.isEmpty else { return }
            storeCache(sourceKey: draft.sourceKey, target: draft.target, rawText: draft.rawText,
                       cleanedText: draft.cleanedText, translated: cleanedTranslated)
            if !Task.isCancelled, draft.generation == draftGeneration {
                await draftEvent(draft.session, cleanedTranslated, draft.mergesWithLast)
            }
        } catch {
            // Silently ignore transient draft errors; final captions handle user-facing error notices.
        }
    }

    @available(macOS 26.0, *)
    private func translateFinalBatch(_ batch: [FinalTranslationJob], worker id: UUID, pool: inout TranslationSessionPool) async {
        guard let first = batch.first else { return }
        let pairKey = "\(first.sourceKey)/\(first.options.target)"
        do {
            try Task.checkCancellation()
            let session = try await pool.resolve(sourceKey: first.sourceKey, target: first.options.target)
            try Task.checkCancellation()
            cancelInference = { session.cancel() }
            defer { if self.worker?.id == id { cancelInference = nil } }

            var uncachedJobs: [FinalTranslationJob] = []
            for job in batch {
                if let hit = lookupCache(sourceKey: job.sourceKey, target: job.options.target,
                                         rawText: job.caption.original, cleanedText: job.storedOriginal) {
                    try Task.checkCancellation()
                    await event(job.caption.id, hit, job.options.target)
                    try? await store.setTranslation(hit, target: job.options.target, for: job.caption.id, original: job.storedOriginal)
                } else {
                    uncachedJobs.append(job)
                }
            }

            if uncachedJobs.count == 1, let job = uncachedJobs.first {
                let text = CaptionFormatting.clean(try await session.translate(job.caption.original).targetText)
                try await deliver(text, for: job)
            } else if !uncachedJobs.isEmpty {
                let requests = uncachedJobs.enumerated().map {
                    TranslationSession.Request(sourceText: $1.caption.original, clientIdentifier: "\($0)")
                }
                for response in try await session.translations(from: requests) {
                    guard let idStr = response.clientIdentifier, let idx = Int(idStr), uncachedJobs.indices.contains(idx) else { continue }
                    try await deliver(CaptionFormatting.clean(response.targetText), for: uncachedJobs[idx])
                }
            }
            pool.warned.remove(pairKey)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if pool.warned.insert(pairKey).inserted { await notice(error.localizedDescription) }
        }
    }

    private func deliver(_ text: String, for job: FinalTranslationJob) async throws {
        guard !text.isEmpty else { return }
        let trimmedRaw = job.caption.original.trimmingCharacters(in: .whitespacesAndNewlines)
        storeCache(sourceKey: job.sourceKey, target: job.options.target, rawText: trimmedRaw,
                   cleanedText: job.storedOriginal, translated: text)
        try Task.checkCancellation()
        await event(job.caption.id, text, job.options.target)
        try await store.setTranslation(text, target: job.options.target, for: job.caption.id, original: job.storedOriginal)
    }

    // Exposed for deterministic property testing of queue/cache/generation invariants.
    func pendingFinalTargets() -> [String] { pendingFinals.map(\.options.target) }
    func currentDraftGeneration() -> UInt64 { draftGeneration }
}
