import Foundation
import Testing

@Test func voiceprintLibraryMatchesMultipleEnrolledSpeakers() throws {
    let me = try #require(EnrolledSpeaker(name: "Me", isMe: true, embeddings: [[1, 0, 0, 0]]))
    let alice = try #require(EnrolledSpeaker(name: "Alice", isMe: false, embeddings: [[0, 1, 0, 0]]))
    var library = VoiceprintLibrary()
    library.upsert(me)
    library.upsert(alice)

    #expect(library.hasMe)
    #expect(library.match([0.98, 0.1, 0, 0])?.name == "Me")
    #expect(library.match([0.05, 0.99, 0, 0])?.name == "Alice")
    #expect(library.match([0, 0, 1, 0]) == nil)
    #expect(library.match([1, 0]) == nil) // dimension mismatch
}

@Test func sessionSpeakerClustererSeparatesUnknownSpeakersAndResets() throws {
    let me = try #require(EnrolledSpeaker(name: "Me", isMe: true, embeddings: [[1, 0, 0, 0]]))
    let library = VoiceprintLibrary(speakers: [me])
    var clusterer = SessionSpeakerClusterer()

    // Enrolled speaker is recognized by name
    #expect(clusterer.assign([0.99, 0.05, 0, 0], enrolled: library) == "Me")
    // First unknown person becomes Speaker 1
    #expect(clusterer.assign([0, 1, 0, 0], enrolled: library) == "Speaker 1")
    // Second distinct unknown person becomes Speaker 2
    #expect(clusterer.assign([0, 0, 1, 0], enrolled: library) == "Speaker 2")
    // Similar voice to first unknown person maps back to Speaker 1
    #expect(clusterer.assign([0, 0.96, 0.12, 0], enrolled: library) == "Speaker 1")
    // Third distinct unknown person becomes Speaker 3
    #expect(clusterer.assign([0, 0, 0, 1], enrolled: library) == "Speaker 3")

    // Resetting for a new archive starts numbering fresh at Speaker 1
    clusterer.reset()
    #expect(clusterer.assign([0, 0, 1, 0], enrolled: library) == "Speaker 1")
}

@Test func voiceprintStoreSavesRemovesIndividualAndClearsAll() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "Voiceprint.json")

    let me = try #require(EnrolledSpeaker(name: "Me", isMe: true, embeddings: [[1, 0, 0]]))
    let bob = try #require(EnrolledSpeaker(name: "Bob", isMe: false, embeddings: [[0, 1, 0]]))
    var library = VoiceprintLibrary(speakers: [me, bob])
    try VoiceprintStore.save(library, to: file)

    var loaded = VoiceprintStore.load(from: file)
    #expect(loaded == library)

    library.remove(id: bob.id)
    try VoiceprintStore.save(library, to: file)
    loaded = VoiceprintStore.load(from: file)
    #expect(loaded.speakers.map(\.name) == ["Me"])

    try VoiceprintStore.clear(at: file)
    #expect(VoiceprintStore.load(from: file).speakers.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try VoiceprintStore.clear(at: file)
}

@Test func audioWindowBufferSlicesRequestedRangeAndEvictsOldChunks() {
    var buffer = AudioWindowBuffer(retentionSeconds: 2.0)
    let oneSecond = [Float](repeating: 1.0, count: AudioFrame.rate)
    let twoSecond = [Float](repeating: 2.0, count: AudioFrame.rate)
    let threeSecond = [Float](repeating: 3.0, count: AudioFrame.rate)
    buffer.append(start: 0.0, samples: oneSecond)
    buffer.append(start: 1.0, samples: twoSecond)
    buffer.append(start: 2.0, samples: threeSecond)

    let mid = buffer.slice(from: 1.5, to: 2.5)
    #expect(mid.count == AudioFrame.rate)
    #expect(mid.first == 2.0)
    #expect(mid.last == 3.0)
}

@Test func archivePersistsMultiSpeakerTagsEditsAndExportsThem() async throws {
    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = ArchiveStore(url: url)
    let session = ArchiveEntry(title: "Meeting", source: "Microphone", started: Date(timeIntervalSince1970: 1_700_000_000))
    let mine = Caption(start: 0.0, end: 2.0, original: "Hello everyone", sourceLanguage: "en-US", speaker: "Me")
    let spk1 = Caption(start: 2.5, end: 4.5, original: "Hi there", sourceLanguage: "en-US", speaker: "Speaker 1")
    let spk2 = Caption(start: 5.0, end: 7.0, original: "Let's begin", sourceLanguage: "en-US", speaker: "Speaker 2")
    try await store.append(mine, to: session)
    try await store.append(spk1, to: session)
    try await store.append(spk2, to: session)

    var loaded = try await store.captions(in: session.id)
    #expect(loaded.map(\.speaker) == ["Me", "Speaker 1", "Speaker 2"])

    var renamed = loaded[1]
    renamed.speaker = "Alice"
    try await store.edit(renamed)
    loaded = try await store.captions(in: session.id)
    #expect(loaded.map(\.speaker) == ["Me", "Alice", "Speaker 2"])

    let transcript = ArchivedTranscript(session: session, captions: loaded)
    let txt = String(decoding: try TranscriptFile.encode(transcript, format: .txt), as: UTF8.self)
    #expect(txt.contains("Me"))
    #expect(txt.contains("Alice"))
    #expect(txt.contains("Speaker 2"))
    let srt = String(decoding: try TranscriptFile.encode(transcript, format: .srt), as: UTF8.self)
    #expect(srt.contains("Me: Hello everyone"))
    #expect(srt.contains("Alice: Hi there"))
    #expect(srt.contains("Speaker 2: Let's begin"))
}

@Test func voiceprintLibraryMergesCrossChannelSamplesAndArchiveBulkRenames() async throws {
    var library = VoiceprintLibrary()
    library.merge(name: "Alice", embeddings: [[1, 0, 0, 0]])
    library.merge(name: "alice", embeddings: [[0, 1, 0, 0]])
    #expect(library.speakers.count == 1)
    #expect(library.speakers[0].name == "Alice")
    #expect(library.speakers[0].sampleCount == 2)
    #expect(library.match([0.99, 0.05, 0, 0])?.name == "Alice")
    #expect(library.match([0.05, 0.99, 0, 0])?.name == "Alice")

    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = ArchiveStore(url: url)
    let session = ArchiveEntry(title: "Sync", source: "System Audio", started: Date(timeIntervalSince1970: 1_700_000_000))
    try await store.append(Caption(start: 0, end: 2, original: "First", sourceLanguage: "en-US", speaker: "Speaker 1"), to: session)
    try await store.append(Caption(start: 2.5, end: 4, original: "Second", sourceLanguage: "en-US", speaker: "Speaker 2"), to: session)
    try await store.append(Caption(start: 4.5, end: 6, original: "Third", sourceLanguage: "en-US", speaker: "Speaker 1"), to: session)
    try await store.saveSpeakerEmbeddings([[0, 0, 1, 0]], label: "Speaker 1", in: session.id)

    try await store.renameSpeaker(from: "Speaker 1", to: "Alice", in: session.id)
    let captions = try await store.captions(in: session.id)
    #expect(captions.map(\.speaker) == ["Alice", "Speaker 2", "Alice"])
    let moved = try await store.speakerEmbeddings(label: "Alice", in: session.id)
    #expect(moved.count == 1)
    #expect(try await store.speakerEmbeddings(label: "Speaker 1", in: session.id).isEmpty)

    try await store.clearAllSpeakerEmbeddings()
    #expect(try await store.speakerEmbeddings(label: "Alice", in: session.id).isEmpty)
}
