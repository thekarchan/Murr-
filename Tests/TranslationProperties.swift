import Foundation
import Testing

private actor TranslationEvents {
    private(set) var count = 0
    func record() { count += 1 }
}

@Test(arguments: Array(1...24))
func disabledTranslationRejectsQueuedSubmissionsAndOlderConfiguration(revision: Int) async throws {
    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = ArchiveStore(url: url)
    let events = TranslationEvents()
    let translator = LiveTranslation(store: store, event: { _, _, _ in await events.record() },
                                     draftEvent: { _, _, _ in await events.record() },
                                     notice: { _ in await events.record() })
    let disabled = TranslationOptions(enabled: false, target: "fr")
    let stale = TranslationOptions(enabled: true, target: "de")
    await translator.configure(disabled, revision: revision)
    await translator.configure(stale, revision: revision - 1)
    let session = ArchiveEntry(title: "Test", source: "Microphone", started: .now)
    let caption = Caption(start: 0, end: 1, original: "Caption \(revision)", sourceLanguage: "en")
    try await store.append(caption, to: session)
    await translator.submit(caption)
    await translator.submitDraft(rawText: caption.original, cleanedText: caption.original, sourceLanguage: "en",
                                 session: session.id, mergesWithLast: false)
    await translator.finish()
    #expect(await events.count == 0)
    #expect(try await store.captions(in: session.id) == [caption])
}
