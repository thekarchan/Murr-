import Foundation
import Testing

@Test(arguments: Array(0..<36))
func archiveGroupingMatchesSidebarReference(seed: Int) {
    var random = SeededValues(seed)
    var calendar = Calendar(identifier: .gregorian)
    let zone = ["UTC", "America/Los_Angeles", "Asia/Taipei", "Pacific/Apia"][seed % 4]
    calendar.timeZone = TimeZone(identifier: zone)!
    let first = [1_730_592_000.0, 1_741_392_000.0, 1_325_116_800.0][seed % 3]
    let entries = (0..<(seed * 3)).map { index in
        ArchiveEntry(title: "\(index)", source: "Test",
                     started: Date(timeIntervalSince1970: first + Double.random(in: -300_000...300_000, using: &random)))
    }
    let actual = ArchiveDay.group(entries, calendar: calendar)
    let days = Set(entries.map { calendar.startOfDay(for: $0.started) }).sorted(by: >)
    #expect(actual.map(\.date) == days)
    #expect(actual.map(\.sessions) == days.map { day in
        entries.filter { calendar.isDate($0.started, inSameDayAs: day) }
    })
}

@Test(arguments: Array(0..<24))
func checkpointRecoverySurvivesReopenAndMatchesArchiveSearch(seed: Int) async throws {
    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let session = ArchiveEntry(title: "Test", source: "Microphone", started: Date(timeIntervalSince1970: Double(seed)))
    let token = ["orchid", "測試字幕", "emoji🙂word", "quote\"inside"][seed % 4]
    let start = Double(seed) / 8
    let confirmed = Caption(start: start, end: start + 1, original: "confirmed", sourceLanguage: "en")
    let superseded = Caption(start: start + 1.25, end: start + 2, original: "superseded", sourceLanguage: "en")
    let shouldRecover = seed.isMultiple(of: 2)
    let latest = Caption(start: shouldRecover ? start + 1.25 : start + 0.25, end: shouldRecover ? start + 2 : start + 0.75,
                         original: token, sourceLanguage: "en")
    try await writeFixture(to: url, session: session, confirmed: confirmed, drafts: [superseded, latest])

    let recovered = ArchiveStore(url: url)
    let rows = try await recovered.captions(in: session.id)
    #expect(rows.map(\.id) == (shouldRecover ? [confirmed.id, latest.id] : [confirmed.id]))
    #expect(rows.map(\.recoveredDraft) == (shouldRecover ? [nil, true] : [nil]))
    #expect(try await recovered.sessions(matching: token).map(\.id) == (shouldRecover ? [session.id] : []))
    #expect(try await recovered.sessions(matching: "superseded").isEmpty)
    #expect(try await recovered.sessions().first?.ended == session.started.addingTimeInterval(shouldRecover ? latest.end : confirmed.end))

    if shouldRecover {
        let edited = "edited \(token)"
        var update = try #require(rows.last)
        update.original = edited
        try await recovered.edit(update)
        try await recovered.setTranslation("stale", target: "fr", for: update.id, original: latest.original)
        try await recovered.setTranslation("new", target: "fr", for: update.id, original: edited)
        let row = try #require(try await recovered.captions(in: session.id).last)
        #expect(row.recoveredDraft == nil)
        #expect(row.translation == "new")
        #expect(try await recovered.sessions(matching: edited).map(\.id) == [session.id])
    }

    try await recovered.remove(session.id)
    let reopened = ArchiveStore(url: url)
    #expect(try await reopened.sessions().isEmpty)
    #expect(try await reopened.captions(in: session.id).isEmpty)
}

@Test(arguments: Array(0..<4))
func checkpointSurvivesAnAbruptProcessExit(seed: Int) async throws {
    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--checkpoint-child", url.path, String(seed)]
    try child.run()
    child.waitUntilExit()
    try #require(child.terminationReason == .uncaughtSignal)
    try #require(child.terminationStatus == SIGKILL)
    let store = ArchiveStore(url: url)
    let session = try #require(try await store.sessions().first)
    let rows = try await store.captions(in: session.id)
    #expect(rows.map(\.original) == ["committed \(seed)", "draft \(seed)"])
    #expect(rows.map(\.recoveredDraft) == [nil, true])
}

func writeInterruptedCheckpoint(at url: URL, seed: Int) async throws {
    let session = ArchiveEntry(title: "Crash fixture", source: "System Audio", started: Date(timeIntervalSince1970: 0))
    let store = ArchiveStore(url: url)
    let start = Double(seed) / 4
    try await store.append(Caption(start: start, end: start + 1, original: "committed \(seed)", sourceLanguage: "en"), to: session)
    try await store.checkpoint(Caption(start: start + 1, end: start + 2, original: "draft \(seed)", sourceLanguage: "en"), in: session)
    kill(getpid(), SIGKILL)
}

func temporaryArchive() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appending(path: "Captions.sqlite3")
}

private func writeFixture(to url: URL, session: ArchiveEntry, confirmed: Caption, drafts: [Caption]) async throws {
    let store = ArchiveStore(url: url)
    try await store.append(confirmed, to: session)
    for draft in drafts { try await store.checkpoint(draft, in: session) }
}
