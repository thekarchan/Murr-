import AVFoundation
import Foundation
import Observation
import SwiftUI

struct EnrolledSpeaker: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var isMe: Bool
    let embeddings: [[Float]]
    let createdAt: Date

    var dimension: Int { embeddings.first?.count ?? 0 }
    var sampleCount: Int { embeddings.count }

    init?(id: UUID = UUID(), name: String, isMe: Bool = false, embeddings: [[Float]], createdAt: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = embeddings.compactMap(VoiceprintMath.normalize)
        guard let dim = normalized.first?.count, dim > 0,
              normalized.allSatisfy({ $0.count == dim }) else { return nil }
        self.id = id
        self.name = trimmed
        self.isMe = isMe
        self.embeddings = normalized
        self.createdAt = createdAt
    }

    func similarity(to candidate: [Float]) -> Float {
        guard let unit = VoiceprintMath.normalize(candidate), unit.count == dimension else { return -1 }
        var best: Float = -1
        for reference in embeddings {
            let score = VoiceprintMath.dot(reference, unit)
            if score > best { best = score }
        }
        if embeddings.count > 1, let centroid = VoiceprintMath.centroid(of: embeddings) {
            let centroidScore = VoiceprintMath.dot(centroid, unit)
            if centroidScore > best { best = centroidScore }
        }
        return best
    }
}

struct VoiceprintLibrary: Codable, Equatable, Sendable {
    static let defaultEnrolledThreshold: Float = 0.56
    static let defaultClusterThreshold: Float = 0.50

    var speakers: [EnrolledSpeaker]

    init(speakers: [EnrolledSpeaker] = []) {
        self.speakers = speakers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decoded = try? container.decode([EnrolledSpeaker].self, forKey: .speakers) {
            self.speakers = decoded
            return
        }
        // Backward compatibility with legacy single-profile format.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if let embeddings = try? legacy.decode([[Float]].self, forKey: .embeddings),
           let createdAt = try? legacy.decode(Date.self, forKey: .createdAt),
           let me = EnrolledSpeaker(name: "Me", isMe: true, embeddings: embeddings, createdAt: createdAt) {
            self.speakers = [me]
            return
        }
        self.speakers = []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(speakers, forKey: .speakers)
    }

    private enum CodingKeys: String, CodingKey { case speakers }
    private enum LegacyKeys: String, CodingKey { case embeddings, createdAt }

    var hasMe: Bool { speakers.contains(where: \.isMe) }

    func match(_ candidate: [Float], threshold: Float = Self.defaultEnrolledThreshold) -> EnrolledSpeaker? {
        guard let unit = VoiceprintMath.normalize(candidate) else { return nil }
        var bestSpeaker: EnrolledSpeaker?
        var bestScore: Float = threshold
        for speaker in speakers {
            let score = speaker.similarity(to: unit)
            if score >= bestScore {
                bestScore = score
                bestSpeaker = speaker
            }
        }
        return bestSpeaker
    }

    mutating func upsert(_ speaker: EnrolledSpeaker) {
        if speaker.isMe, let index = speakers.firstIndex(where: \.isMe) {
            speakers[index] = speaker
        } else if let index = speakers.firstIndex(where: { $0.id == speaker.id || $0.name.caseInsensitiveCompare(speaker.name) == .orderedSame }) {
            speakers[index] = speaker
        } else if speaker.isMe {
            speakers.insert(speaker, at: 0)
        } else {
            speakers.append(speaker)
        }
    }

    mutating func merge(name: String, isMe: Bool = false, embeddings: [[Float]], maxEmbeddings: Int = 12) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = embeddings.compactMap(VoiceprintMath.normalize)
        guard !normalized.isEmpty else { return }
        let effectiveIsMe = isMe || trimmed.caseInsensitiveCompare("Me") == .orderedSame

        if let index = speakers.firstIndex(where: {
            (effectiveIsMe && $0.isMe) || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            let existing = speakers[index]
            let compatible = normalized.filter { $0.count == existing.dimension }
            guard !compatible.isEmpty else { return }
            let combined = Array((existing.embeddings + compatible).suffix(max(1, maxEmbeddings)))
            if let merged = EnrolledSpeaker(id: existing.id, name: existing.name, isMe: existing.isMe || effectiveIsMe,
                                            embeddings: combined, createdAt: Date()) {
                speakers[index] = merged
            }
        } else if let created = EnrolledSpeaker(name: trimmed, isMe: effectiveIsMe,
                                                embeddings: Array(normalized.suffix(max(1, maxEmbeddings)))) {
            if effectiveIsMe {
                speakers.insert(created, at: 0)
            } else {
                speakers.append(created)
            }
        }
    }

    mutating func remove(id: UUID) {
        speakers.removeAll { $0.id == id }
    }
}

enum VoiceprintMath {
    static func normalize(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        var sum: Double = 0
        for value in vector {
            guard value.isFinite else { return nil }
            sum += Double(value) * Double(value)
        }
        let norm = sqrt(sum)
        guard norm > 1e-8 else { return nil }
        let scale = Float(1.0 / norm)
        return vector.map { $0 * scale }
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        var total: Double = 0
        for index in a.indices {
            total += Double(a[index]) * Double(b[index])
        }
        return Float(total)
    }

    static func centroid(of vectors: [[Float]]) -> [Float]? {
        guard let first = vectors.first else { return nil }
        var mean = [Float](repeating: 0, count: first.count)
        for vector in vectors {
            guard vector.count == first.count else { return nil }
            for index in mean.indices {
                mean[index] += vector[index]
            }
        }
        return normalize(mean)
    }
}

enum SpeakerAppearance {
    private static let palette: [Color] = [
        Color(red: 0.30, green: 0.78, blue: 0.72), // teal
        Color(red: 0.95, green: 0.62, blue: 0.28), // amber
        Color(red: 0.68, green: 0.56, blue: 0.96), // lavender
        Color(red: 0.94, green: 0.48, blue: 0.64), // rose
        Color(red: 0.45, green: 0.80, blue: 0.48), // mint
        Color(red: 0.42, green: 0.68, blue: 0.98)  // sky
    ]

    static func color(for label: String) -> Color {
        if label.caseInsensitiveCompare("Me") == .orderedSame {
            return .accentColor
        }
        if label.hasPrefix("Speaker "), let number = Int(label.dropFirst("Speaker ".count)), number >= 1 {
            return palette[(number - 1) % palette.count]
        }
        var hash = 5381
        for byte in label.utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        return palette[abs(hash) % palette.count]
    }
}

enum VoiceprintStore {
    static func load(from url: URL = MurrPaths.voiceprint) -> VoiceprintLibrary {
        guard let data = try? Data(contentsOf: url),
              let library = try? JSONDecoder().decode(VoiceprintLibrary.self, from: data) else {
            return VoiceprintLibrary()
        }
        return library
    }

    static func save(_ library: VoiceprintLibrary, to url: URL = MurrPaths.voiceprint) throws {
        if library.speakers.isEmpty {
            try clear(at: url)
            return
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(library)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func clear(at url: URL = MurrPaths.voiceprint) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

final class VoiceprintExtractor: @unchecked Sendable {
    static let minimumSamples = 8_000 // 0.5 seconds at 16 kHz

    private let context: OpaquePointer
    private let dim: Int
    private let lock = NSLock()

    init(libraryURL: URL? = Bundle.main.privateFrameworksURL?.appending(path: "libsherpa-onnx-c-api.dylib"),
         modelURL: URL = ModelAssets.voiceprintModelURL) throws {
        guard let libraryURL, FileManager.default.fileExists(atPath: libraryURL.path) else {
            throw MurrError("The local speaker engine is missing from this installation of Murr.")
        }
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw MurrError("Download the local voiceprint model first.")
        }
        guard let context = MRSpeakerCreate(libraryURL.path, modelURL.path) else {
            throw MurrError("Could not load the local voiceprint model. Try redownloading it.")
        }
        let dim = Int(MRSpeakerDim(context))
        guard dim > 0 else {
            MRSpeakerDestroy(context)
            throw MurrError("The local voiceprint model returned an invalid embedding dimension.")
        }
        self.context = context
        self.dim = dim
    }

    deinit { MRSpeakerDestroy(context) }

    func extract(samples: [Float]) -> [Float]? {
        guard samples.count >= Self.minimumSamples else { return nil }
        var output = [Float](repeating: 0, count: dim)
        let written: Int32 = lock.withLock {
            samples.withUnsafeBufferPointer { input in
                guard let base = input.baseAddress else { return 0 }
                return output.withUnsafeMutableBufferPointer { dest in
                    guard let destBase = dest.baseAddress else { return 0 }
                    return MRSpeakerExtract(context, base, Int32(input.count), destBase, Int32(dim))
                }
            }
        }
        guard Int(written) == dim else { return nil }
        return VoiceprintMath.normalize(output)
    }
}

struct SessionSpeakerClusterer: Sendable {
    private struct Cluster: Sendable {
        var label: String
        var centroid: [Float]
        var samples: [[Float]]

        func similarity(to unit: [Float]) -> Float {
            var best = VoiceprintMath.dot(centroid, unit)
            for sample in samples {
                let score = VoiceprintMath.dot(sample, unit)
                if score > best { best = score }
            }
            return best
        }

        mutating func absorb(_ unit: [Float]) {
            if samples.count < 8 {
                samples.append(unit)
            } else {
                samples.removeFirst()
                samples.append(unit)
            }
            if let updated = VoiceprintMath.centroid(of: samples) {
                centroid = updated
            }
        }
    }

    private var clusters: [Cluster] = []
    private let threshold: Float
    private let maxClusters: Int

    init(threshold: Float = VoiceprintLibrary.defaultClusterThreshold, maxClusters: Int = 16) {
        self.threshold = threshold
        self.maxClusters = max(1, maxClusters)
    }

    mutating func reset() {
        clusters.removeAll(keepingCapacity: true)
    }

    func embeddings(for label: String) -> [[Float]] {
        clusters.first(where: { $0.label == label })?.samples ?? []
    }

    mutating func renameCluster(from oldLabel: String, to newLabel: String) {
        guard let index = clusters.firstIndex(where: { $0.label == oldLabel }) else { return }
        if let existing = clusters.firstIndex(where: { $0.label == newLabel }), existing != index {
            for sample in clusters[index].samples {
                clusters[existing].absorb(sample)
            }
            clusters.remove(at: index)
        } else {
            clusters[index].label = newLabel
        }
    }

    mutating func removeCluster(label: String) {
        clusters.removeAll { $0.label == label }
    }

    mutating func assign(_ embedding: [Float], enrolled: VoiceprintLibrary,
                         enrolledThreshold: Float = VoiceprintLibrary.defaultEnrolledThreshold) -> String? {
        guard let unit = VoiceprintMath.normalize(embedding) else { return nil }
        if let matched = enrolled.match(unit, threshold: enrolledThreshold) {
            return matched.name
        }
        var bestIndex: Int?
        var bestScore: Float = -1
        for (index, cluster) in clusters.enumerated() {
            let score = cluster.similarity(to: unit)
            if score > bestScore {
                bestScore = score
                bestIndex = index
            }
        }
        if let bestIndex, bestScore >= threshold {
            // Only update the centroid on confident matches to prevent drift across speakers.
            if bestScore >= threshold + 0.06 {
                clusters[bestIndex].absorb(unit)
            }
            return clusters[bestIndex].label
        }
        if clusters.count >= maxClusters, let bestIndex {
            return clusters[bestIndex].label
        }
        let label = "Speaker \(clusters.count + 1)"
        clusters.append(Cluster(label: label, centroid: unit, samples: [unit]))
        return label
    }
}

final class VoiceprintMatcher: @unchecked Sendable {
    private let extractor: VoiceprintExtractor
    private let lock = NSLock()
    private var library: VoiceprintLibrary
    private var clusterer: SessionSpeakerClusterer
    private let enrolledThreshold: Float

    init(library: VoiceprintLibrary, extractor: VoiceprintExtractor,
         enrolledThreshold: Float = VoiceprintLibrary.defaultEnrolledThreshold,
         clusterThreshold: Float = VoiceprintLibrary.defaultClusterThreshold) {
        self.library = library
        self.extractor = extractor
        self.enrolledThreshold = enrolledThreshold
        self.clusterer = SessionSpeakerClusterer(threshold: clusterThreshold)
    }

    static func makeIfReady(profileURL: URL = MurrPaths.voiceprint,
                            modelURL: URL = ModelAssets.voiceprintModelURL) -> VoiceprintMatcher? {
        guard let extractor = try? VoiceprintExtractor(modelURL: modelURL) else { return nil }
        let library = VoiceprintStore.load(from: profileURL)
        return VoiceprintMatcher(library: library, extractor: extractor)
    }

    func updateLibrary(_ updated: VoiceprintLibrary) {
        lock.withLock {
            library = updated
        }
    }

    func resetSession() {
        lock.withLock {
            clusterer.reset()
        }
    }

    func embeddings(for label: String) -> [[Float]] {
        lock.withLock {
            clusterer.embeddings(for: label)
        }
    }

    func applySpeakerRename(from oldLabel: String, to newLabel: String, updatedLibrary: VoiceprintLibrary?) {
        lock.withLock {
            if let updatedLibrary {
                library = updatedLibrary
                clusterer.removeCluster(label: oldLabel)
            } else {
                clusterer.renameCluster(from: oldLabel, to: newLabel)
            }
        }
    }

    func identify(samples: [Float]) -> (label: String, clusterEmbeddings: [[Float]])? {
        guard let embedding = extractor.extract(samples: samples) else { return nil }
        return lock.withLock {
            guard let label = clusterer.assign(embedding, enrolled: library, enrolledThreshold: enrolledThreshold) else {
                return nil
            }
            let samples = clusterer.embeddings(for: label)
            return (label, samples.isEmpty ? [embedding] : samples)
        }
    }
}

struct AudioWindowBuffer: Sendable {
    private struct Chunk {
        let start: Double
        let end: Double
        let samples: [Float]
    }

    private var chunks: [Chunk] = []
    private let retentionSeconds: Double

    init(retentionSeconds: Double = 24.0) {
        self.retentionSeconds = retentionSeconds
    }

    mutating func append(start: Double, samples: [Float]) {
        guard !samples.isEmpty else { return }
        let end = start + Double(samples.count) / Double(AudioFrame.rate)
        chunks.append(Chunk(start: start, end: end, samples: samples))
        let cutoff = end - retentionSeconds
        if let firstKept = chunks.firstIndex(where: { $0.end >= cutoff }), firstKept > 0 {
            chunks.removeFirst(firstKept)
        }
    }

    func slice(from start: Double, to end: Double) -> [Float] {
        guard end > start, !chunks.isEmpty else { return [] }
        let rate = Double(AudioFrame.rate)
        var result: [Float] = []
        result.reserveCapacity(min(Int((end - start) * rate) + 320, AudioFrame.rate * 12))
        for chunk in chunks {
            if chunk.end <= start { continue }
            if chunk.start >= end { break }
            let lo = max(0, Int(((start - chunk.start) * rate).rounded(.down)))
            let hi = min(chunk.samples.count, Int(((end - chunk.start) * rate).rounded(.up)))
            if lo < hi {
                result.append(contentsOf: chunk.samples[lo..<hi])
            }
        }
        return result
    }
}

@MainActor @Observable
final class VoiceprintEnrollment {
    enum State: Equatable {
        case idle
        case downloadingModel(targetName: String)
        case recording(targetName: String, progress: Double, voiceActive: Bool)
        case processing(targetName: String)
    }

    static let targetVoicedSamples = AudioFrame.rate * 5 // 5 seconds of voiced speech

    private(set) var library: VoiceprintLibrary
    private(set) var state: State = .idle
    var failure: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activeCapture: AudioCapture?

    var speakers: [EnrolledSpeaker] { library.speakers }
    var hasEnrolledSpeakers: Bool { !library.speakers.isEmpty }
    var hasMe: Bool { library.hasMe }
    var isBusy: Bool { state != .idle }

    init() {
        library = VoiceprintStore.load()
    }

    func reload() {
        library = VoiceprintStore.load()
    }

    func startEnrollment(name: String, isMe: Bool, existingID: UUID? = nil,
                         deviceUID: String?, downloads: ModelDownloads, permissions: PermissionCenter) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isBusy, !trimmed.isEmpty else { return }
        failure = nil
        task = Task { [weak self] in
            guard let self else { return }
            await self.runEnrollment(name: trimmed, isMe: isMe, existingID: existingID,
                                     deviceUID: deviceUID, downloads: downloads, permissions: permissions)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        let capture = activeCapture
        activeCapture = nil
        if let capture {
            Task { await capture.stop() }
        }
        state = .idle
    }

    func remove(id: UUID) {
        guard !isBusy else { return }
        var updated = library
        updated.remove(id: id)
        do {
            try VoiceprintStore.save(updated)
            library = updated
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    func clearAll() {
        cancel()
        do {
            try VoiceprintStore.clear()
            library = VoiceprintLibrary()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    func mergeFromSession(name: String, embeddings: [[Float]]) throws {
        var updated = library
        updated.merge(name: name, embeddings: embeddings)
        try VoiceprintStore.save(updated)
        library = updated
        failure = nil
    }

    private func runEnrollment(name: String, isMe: Bool, existingID: UUID?,
                               deviceUID: String?, downloads: ModelDownloads, permissions: PermissionCenter) async {
        defer {
            activeCapture = nil
            state = .idle
            task = nil
        }

        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        permissions.refresh()
        guard allowed else {
            failure = "Allow microphone access for Murr in System Settings."
            return
        }

        if !downloads.voiceprintInstalled {
            state = .downloadingModel(targetName: name)
            let ready = await downloads.downloadVoiceprint()
            guard !Task.isCancelled else { return }
            guard ready else {
                failure = downloads.failure ?? "Could not download the local voiceprint model."
                return
            }
        }

        let capture = AudioCapture()
        activeCapture = capture
        do {
            let take = try await capture.start(CaptureSource(mode: .microphone, deviceUID: deviceUID))
            state = .recording(targetName: name, progress: 0, voiceActive: false)
            var gate = VoiceGate()
            var voicedSamples: [Float] = []
            voicedSamples.reserveCapacity(Self.targetVoicedSamples + AudioFrame.rate)
            var silenceCount = 0

            for await event in take.stream {
                if Task.isCancelled { break }
                guard case .frame(let frame) = event else { continue }
                let (speechFrame, _) = gate.process(frame)
                if speechFrame.voiced {
                    voicedSamples.append(contentsOf: frame.samples)
                    silenceCount = 0
                } else if !voicedSamples.isEmpty, silenceCount < AudioFrame.rate / 3 {
                    voicedSamples.append(contentsOf: frame.samples)
                    silenceCount += frame.samples.count
                }
                let progress = min(1.0, Double(voicedSamples.count) / Double(Self.targetVoicedSamples))
                state = .recording(targetName: name, progress: progress, voiceActive: speechFrame.voiced)
                if voicedSamples.count >= Self.targetVoicedSamples {
                    break
                }
            }
            await capture.stop()
            activeCapture = nil
            guard !Task.isCancelled else { return }

            guard voicedSamples.count >= VoiceprintExtractor.minimumSamples else {
                failure = "Not enough voice detected. Please speak clearly into the microphone and try again."
                return
            }

            state = .processing(targetName: name)
            let samples = voicedSamples
            let currentLibrary = library
            let updatedLibrary: VoiceprintLibrary = try await Task.detached(priority: .userInitiated) {
                let extractor = try VoiceprintExtractor()
                let segments = Self.enrollmentSegments(from: samples)
                let embeddings = segments.compactMap { extractor.extract(samples: $0) }
                guard let speaker = EnrolledSpeaker(id: existingID ?? UUID(), name: name, isMe: isMe, embeddings: embeddings) else {
                    throw MurrError("Could not extract a voiceprint from the recording. Please try again.")
                }
                var next = currentLibrary
                next.upsert(speaker)
                try VoiceprintStore.save(next)
                return next
            }.value

            guard !Task.isCancelled else { return }
            library = updatedLibrary
        } catch {
            await capture.stop()
            activeCapture = nil
            if !Task.isCancelled {
                failure = error.localizedDescription
            }
        }
    }

    nonisolated static func enrollmentSegments(from samples: [Float]) -> [[Float]] {
        let total = samples.count
        guard total >= VoiceprintExtractor.minimumSamples else { return [] }
        let minChunk = AudioFrame.rate * 2 // 2 seconds
        if total < minChunk * 2 {
            return [samples]
        }
        let half = total / 2
        let midStart = max(0, (total - minChunk) / 2)
        let midEnd = min(total, midStart + minChunk)
        return [
            Array(samples[0..<half]),
            Array(samples[midStart..<midEnd]),
            Array(samples[half..<total])
        ]
    }
}
