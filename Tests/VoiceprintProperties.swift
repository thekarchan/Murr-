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

@Test func voiceprintAudioPreparesFarFieldSpeechAndRejectsSilencePaddedClicks() {
    let rate = AudioFrame.rate
    let halfSecSilence = [Float](repeating: 0.0001, count: rate / 2)
    // 0.25s voiced burst padded with 1.0s silence: raw length is 1.25s (>= 0.5s), but voiced speech is too short.
    let briefBurst = (0..<(rate / 4)).map { i in Float(sin(Double(i) * 0.12)) * 0.05 }
    #expect(VoiceprintAudio.prepare(samples: halfSecSilence + briefBurst + halfSecSilence) == nil)

    // 1.0s quiet far-field speech (-36 dB, RMS ~0.011) with DC offset and 1.0s leading/trailing silence.
    let quietSpeech = (0..<rate).map { i -> Float in
        0.015 + Float(sin(Double(i) * 0.09)) * 0.016
    }
    let paddedQuiet = halfSecSilence.map { $0 + 0.015 } + quietSpeech + halfSecSilence.map { $0 + 0.015 }
    let prepared = VoiceprintAudio.prepare(samples: paddedQuiet)
    #expect(prepared != nil)
    if let prepared {
        #expect(prepared.voicedDuration >= 0.95 && prepared.voicedDuration <= 1.05)
        // Trimmed out most of the 1.0s dead silence padding while keeping onset/offset margin.
        #expect(prepared.samples.count <= rate + 5 * VoiceprintAudio.frameSamples)
        let peak = prepared.samples.map { abs($0) }.max() ?? 0
        #expect(peak > 0.04 && peak <= 0.96)
    }
}

@Test func voiceprintSanitizationPrunesNoiseDuplicatesAndPreservesAnchors() throws {
    // Realistic enrollment embeddings (~0.82 mutual cosine similarity, distinct enough not to be >0.985 duplicates)
    let coreA: [Float] = [0.92, 0.38, 0.08, 0.0, 0.0, 0.0]
    let coreB: [Float] = [0.90, -0.18, 0.39, 0.0, 0.0, 0.0]
    let coreC: [Float] = [0.89, 0.12, -0.22, 0.38, 0.0, 0.0]
    let duplicateA: [Float] = [0.921, 0.379, 0.080, 0.0, 0.0, 0.0] // dot > 0.999 with coreA
    let pureNoise: [Float] = [0.0, 0.0, 0.0, 0.0, 0.0, 1.0]        // orthogonal noise outlier
    let crossChannel: [Float] = [0.32, 0.05, 0.02, 0.0, 0.94, 0.0] // ~0.30 similarity to core

    let speaker = try #require(EnrolledSpeaker(
        name: "Me",
        isMe: true,
        embeddings: [coreA, coreB, coreC, duplicateA, pureNoise, pureNoise, crossChannel]
    ))
    // duplicateA collapsed into coreA, both pureNoise copies deduped & pruned, 3 core + 1 crossChannel kept = 4 embeddings.
    #expect(speaker.sampleCount == 4)
    #expect(speaker.similarity(to: pureNoise) < 0.15)
    #expect(speaker.similarity(to: coreA) > 0.85)
}

@Test func sessionClustererConsolidatesNoisyShortTurnsPromotesToEnrolledAndAvoidsLabelCollision() throws {
    // True speaker direction along axis 0, with high-dimensional orthogonal phonetic noise on individual short clips.
    let alice = try #require(EnrolledSpeaker(name: "Alice", embeddings: [[1, 0, 0, 0, 0, 0]]))
    let library = VoiceprintLibrary(speakers: [alice])
    var clusterer = SessionSpeakerClusterer()

    // u1: short noisy utterance of Alice (cos = 0.41 < single-utterance match bar -> provisional Speaker 1).
    let rawU1 = clusterer.assignDetailed([0.41, 0.64, 0.65, 0, 0, 0], voicedDuration: 0.9, startTime: 0.0, endTime: 0.9, enrolled: library)
    let u1 = try #require(rawU1)
    #expect(u1.label == "Speaker 1")
    #expect(u1.promotedFrom == nil)

    // Distinct unknown speaker -> Speaker 2.
    let rawUnknownB = clusterer.assignDetailed([0, 0, 0, 1, 0, 0], voicedDuration: 1.5, startTime: 1.2, endTime: 2.7, enrolled: library)
    let unknownB = try #require(rawUnknownB)
    #expect(unknownB.label == "Speaker 2")

    // u2 clusters with Speaker 1 (dot ≈ 0.402 >= 0.39), and their denoised 2-utterance centroid aligns with Alice (cos ≈ 0.56 >= 0.48),
    // automatically promoting Speaker 1 -> Alice!
    let rawU2 = clusterer.assignDetailed([0.44, 0.60, -0.25, 0, -0.62, 0], voicedDuration: 1.3, startTime: 3.0, endTime: 4.3, enrolled: library)
    let u2 = try #require(rawU2)
    #expect(u2.label == "Alice")
    #expect(u2.promotedFrom == "Speaker 1")

    // Session adaptation also learned Alice's room acoustic shift along axis 1, so a subsequent shifted clip matches Alice directly.
    let rawU3 = clusterer.assignDetailed([0.38, 0.85, 0.20, 0, -0.30, 0], voicedDuration: 1.1, startTime: 4.8, endTime: 5.9, enrolled: library)
    let u3 = try #require(rawU3)
    #expect(u3.label == "Alice")

    // Next brand-new unknown speaker gets Speaker 3, never colliding with existing Speaker 2 after Speaker 1 was promoted.
    let rawUnknownC = clusterer.assignDetailed([0, 0, 0, 0, 0, 1], voicedDuration: 1.5, startTime: 7.0, endTime: 8.5, enrolled: library)
    let unknownC = try #require(rawUnknownC)
    #expect(unknownC.label == "Speaker 3")
}
