import Accelerate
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
    private let centroid: [Float]

    var dimension: Int { embeddings.first?.count ?? 0 }
    var sampleCount: Int { embeddings.count }

    private enum CodingKeys: String, CodingKey {
        case id, name, isMe, embeddings, createdAt
    }

    init?(id: UUID = UUID(), name: String, isMe: Bool = false, embeddings: [[Float]], createdAt: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sanitized = VoiceprintMath.sanitizeEmbeddings(embeddings)
        guard let dim = sanitized.first?.count, dim > 0,
              let centroid = VoiceprintMath.centroid(of: sanitized) else { return nil }
        self.id = id
        self.name = trimmed
        self.isMe = isMe
        self.embeddings = sanitized
        self.createdAt = createdAt
        self.centroid = centroid
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let isMe = (try? container.decodeIfPresent(Bool.self, forKey: .isMe)) ?? false
        let rawEmbeddings = try container.decode([[Float]].self, forKey: .embeddings)
        let createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        guard let valid = Self(id: id, name: name, isMe: isMe, embeddings: rawEmbeddings, createdAt: createdAt) else {
            throw DecodingError.dataCorruptedError(forKey: .embeddings, in: container, debugDescription: "Invalid speaker embeddings")
        }
        self = valid
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(isMe, forKey: .isMe)
        try container.encode(embeddings, forKey: .embeddings)
        try container.encode(createdAt, forKey: .createdAt)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.isMe == rhs.isMe
            && lhs.embeddings == rhs.embeddings
            && lhs.createdAt == rhs.createdAt
    }

    func centroidSimilarity(to unit: [Float]) -> Float {
        guard unit.count == dimension else { return -1 }
        return VoiceprintMath.dot(centroid, unit)
    }

    func similarity(to candidate: [Float]) -> Float {
        guard let unit = VoiceprintMath.normalize(candidate), unit.count == dimension else { return -1 }
        if embeddings.count == 1 {
            return VoiceprintMath.dot(embeddings[0], unit)
        }
        let centroidScore = VoiceprintMath.dot(centroid, unit)
        if embeddings.count == 2 {
            return max(centroidScore, max(VoiceprintMath.dot(embeddings[0], unit), VoiceprintMath.dot(embeddings[1], unit)))
        }
        var top1: Float = -1
        var top2: Float = -1
        for reference in embeddings {
            let score = VoiceprintMath.dot(reference, unit)
            if score >= top1 {
                top2 = top1
                top1 = score
            } else if score > top2 {
                top2 = score
            }
        }
        // Blend centroid with unit-norm top-2 references to prevent norm-shrinkage score inflation on multi-sample profiles
        // while preserving cross-channel recall when at least one anchor and the profile agree.
        let topPair = 0.65 * top1 + 0.35 * top2
        let calibrated = 0.45 * centroidScore + 0.55 * topPair
        let crossChannel = min(top1, 0.50 * top1 + 0.50 * max(centroidScore, top2))
        return max(calibrated, crossChannel)
    }
}

struct VoiceprintLibrary: Codable, Equatable, Sendable {
    static let defaultEnrolledThreshold: Float = 0.50
    static let defaultClusterThreshold: Float = 0.43

    struct MatchResult: Equatable, Sendable {
        let speaker: EnrolledSpeaker
        let score: Float
        let margin: Float
    }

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

    func matchBest(
        _ candidate: [Float],
        threshold: Float = Self.defaultEnrolledThreshold,
        activeSpeaker: String? = nil,
        voicedDuration: Double = 1.5,
        sessionCentroids: [String: [Float]] = [:]
    ) -> MatchResult? {
        guard !speakers.isEmpty, let unit = VoiceprintMath.normalize(candidate) else { return nil }
        var bestSpeaker: EnrolledSpeaker?
        var bestScore: Float = -1
        var secondBestScore: Float = -1

        for speaker in speakers where speaker.dimension == unit.count {
            let permanentScore = speaker.similarity(to: unit)
            var score = permanentScore
            if permanentScore >= 0.30,
               let adapted = sessionCentroids[speaker.name],
               adapted.count == unit.count {
                let adaptedScore = 0.88 * VoiceprintMath.dot(adapted, unit)
                if adaptedScore > score {
                    score = adaptedScore
                }
            }
            if score > bestScore {
                secondBestScore = bestScore
                bestScore = score
                bestSpeaker = speaker
            } else if score > secondBestScore {
                secondBestScore = score
            }
        }

        guard let bestSpeaker else { return nil }
        let hasCompetitor = speakers.count > 1 && secondBestScore > -0.5
        let margin = hasCompetitor ? (bestScore - secondBestScore) : (bestScore - 0.25)

        let confidentDirect = bestScore >= threshold
            && (!hasCompetitor || margin >= 0.045 || bestScore >= threshold + 0.08)
        let clearMedium = voicedDuration >= 0.70
            && bestScore >= threshold - 0.045
            && margin >= 0.11
        let isContinuing = activeSpeaker.map { $0.caseInsensitiveCompare(bestSpeaker.name) == .orderedSame } ?? false
        let turnContinuation = isContinuing
            && bestScore >= threshold - 0.08
            && margin >= 0.09

        guard confidentDirect || clearMedium || turnContinuation else { return nil }
        return MatchResult(speaker: bestSpeaker, score: bestScore, margin: margin)
    }

    func match(_ candidate: [Float], threshold: Float = Self.defaultEnrolledThreshold) -> EnrolledSpeaker? {
        matchBest(candidate, threshold: threshold)?.speaker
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
            let compatible = normalized.filter { candidate in
                guard candidate.count == existing.dimension else { return false }
                let ownScore = existing.similarity(to: candidate)
                for (otherIndex, other) in speakers.enumerated() where otherIndex != index && other.dimension == candidate.count {
                    let otherScore = other.similarity(to: candidate)
                    if otherScore >= 0.48 && otherScore > ownScore + 0.10 {
                        return false
                    }
                }
                return true
            }
            guard !compatible.isEmpty else { return }
            let combined = VoiceprintMath.sanitizeEmbeddings(
                existing.embeddings + compatible,
                maxCount: max(1, maxEmbeddings)
            )
            if let merged = EnrolledSpeaker(id: existing.id, name: existing.name, isMe: existing.isMe || effectiveIsMe,
                                            embeddings: combined, createdAt: Date()) {
                speakers[index] = merged
            }
        } else {
            let sanitized = VoiceprintMath.sanitizeEmbeddings(normalized, maxCount: max(1, maxEmbeddings))
            if let created = EnrolledSpeaker(name: trimmed, isMe: effectiveIsMe, embeddings: sanitized) {
                if effectiveIsMe {
                    speakers.insert(created, at: 0)
                } else {
                    speakers.append(created)
                }
            }
        }
    }

    mutating func remove(id: UUID) {
        speakers.removeAll { $0.id == id }
    }
}

enum VoiceprintMath {
    static let duplicateSimilarityThreshold: Float = 0.985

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

    static func weightedCentroid(of vectors: [[Float]], weights: [Float]) -> [Float]? {
        guard let first = vectors.first, vectors.count == weights.count else { return centroid(of: vectors) }
        var mean = [Float](repeating: 0, count: first.count)
        for (vector, rawWeight) in zip(vectors, weights) {
            guard vector.count == first.count else { return nil }
            let weight = rawWeight.isFinite && rawWeight > 0 ? rawWeight : 1.0
            for index in mean.indices {
                mean[index] += vector[index] * weight
            }
        }
        return normalize(mean)
    }

    /// Deduplicates near-identical vectors, prunes isolated noise outliers when a coherent speaker core exists,
    /// and preserves initial enrollment anchors alongside recent samples when capping capacity.
    static func sanitizeEmbeddings(_ vectors: [[Float]], maxCount: Int? = nil) -> [[Float]] {
        let normalized = vectors.compactMap(normalize)
        guard let dim = normalized.first?.count, dim > 0 else { return [] }
        var unique: [[Float]] = []
        unique.reserveCapacity(normalized.count)
        for vector in normalized where vector.count == dim {
            if !unique.contains(where: { dot($0, vector) >= duplicateSimilarityThreshold }) {
                unique.append(vector)
            }
        }

        if unique.count >= 3 {
            var nearestPeerScores = [Float](repeating: -1, count: unique.count)
            var bestPeerScore: Float = -1
            for i in unique.indices {
                var top1: Float = -1
                for j in unique.indices where i != j {
                    let s = dot(unique[i], unique[j])
                    if s > top1 {
                        top1 = s
                    }
                }
                nearestPeerScores[i] = top1
                if top1 > bestPeerScore {
                    bestPeerScore = top1
                }
            }
            if bestPeerScore >= 0.45 {
                let filtered = zip(unique, nearestPeerScores).compactMap { vector, score in
                    score >= 0.18 ? vector : nil
                }
                if !filtered.isEmpty {
                    unique = filtered
                }
            }
        }

        if let maxCount, maxCount > 0, unique.count > maxCount {
            let anchorCount = min(3, maxCount / 2)
            if anchorCount > 0 {
                let anchors = Array(unique.prefix(anchorCount))
                let tail = Array(unique.suffix(maxCount - anchorCount))
                unique = anchors + tail
            } else {
                unique = Array(unique.suffix(maxCount))
            }
        }
        return unique
    }
}

enum VoiceprintAudio {
    struct Prepared: Sendable {
        let samples: [Float]
        let voicedDuration: Double
    }

    static let frameSamples = 320 // 20 ms at 16 kHz
    static let minimumInputSamples = 8_000 // 0.50 s raw input minimum
    static let minimumVoicedSamples = 8_320 // 0.52 s of voiced speech frames
    static let minimumTrimmedSamples = 8_960 // 0.56 s contiguous speech span

    /// Removes DC offset, trims leading/trailing silence while preserving contiguous phase for STFT/Fbank,
    /// verifies sufficient voiced energy, and boosts very quiet far-field speech above numerical floor.
    static func prepare(samples: [Float]) -> Prepared? {
        guard samples.count >= minimumInputSamples else { return nil }
        var sum: Double = 0
        for sample in samples {
            guard sample.isFinite else { return nil }
            sum += Double(sample)
        }
        let mean = Float(sum / Double(samples.count))
        var centered = [Float](repeating: 0, count: samples.count)
        var negMean = -mean
        samples.withUnsafeBufferPointer { src in
            centered.withUnsafeMutableBufferPointer { dst in
                if let sBase = src.baseAddress, let dBase = dst.baseAddress {
                    vDSP_vsadd(sBase, 1, &negMean, dBase, 1, vDSP_Length(samples.count))
                }
            }
        }

        let frameCount = centered.count / frameSamples
        guard frameCount > 0 else { return nil }
        var frameRMS = [Float](repeating: 0, count: frameCount)
        centered.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for index in 0..<frameCount {
                var rms: Float = 0
                vDSP_rmsqv(base.advanced(by: index * frameSamples), 1, &rms, vDSP_Length(frameSamples))
                frameRMS[index] = rms
            }
        }

        let sortedRMS = frameRMS.sorted()
        let noiseFloor = sortedRMS[Int(Double(frameCount - 1) * 0.10)]
        let speechLevel = sortedRMS[Int(Double(frameCount - 1) * 0.90)]
        guard speechLevel >= 0.0003 else { return nil }

        let gate = max(Float(0.00025), noiseFloor * 1.75, speechLevel * 0.09)
        var firstVoiced: Int?
        var lastVoiced: Int?
        var voicedFrames = 0
        for (index, rms) in frameRMS.enumerated() where rms >= gate {
            if firstVoiced == nil { firstVoiced = index }
            lastVoiced = index
            voicedFrames += 1
        }
        guard let firstVoiced, let lastVoiced else { return nil }
        let voicedSampleCount = voicedFrames * frameSamples
        guard voicedSampleCount >= minimumVoicedSamples else { return nil }

        let lo = max(0, (firstVoiced - 2) * frameSamples)
        let hi = min(centered.count, (lastVoiced + 3) * frameSamples)
        guard hi - lo >= minimumTrimmedSamples else { return nil }

        var trimmed = Array(centered[lo..<hi])
        var rms: Float = 0
        var peak: Float = 0
        trimmed.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(buf.count))
            vDSP_maxmgv(base, 1, &peak, vDSP_Length(buf.count))
        }
        guard rms > 1e-5, peak > 1e-5 else { return nil }

        // Boost quiet far-field speech smoothly without altering normal-volume audio.
        if rms < 0.035 {
            var gain = min(Float(0.055) / rms, Float(0.95) / peak, Float(20.0))
            if gain > 1.05 {
                trimmed.withUnsafeMutableBufferPointer { buf in
                    if let base = buf.baseAddress {
                        vDSP_vsmul(base, 1, &gain, base, 1, vDSP_Length(buf.count))
                    }
                }
            }
        }

        let voicedDuration = Double(voicedSampleCount) / Double(AudioFrame.rate)
        return Prepared(samples: trimmed, voicedDuration: voicedDuration)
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
    struct Extraction: Sendable {
        let embedding: [Float]
        let voicedDuration: Double
    }

    static let minimumSamples = VoiceprintAudio.minimumInputSamples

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

    func extractDetailed(samples: [Float]) -> Extraction? {
        guard let prepared = VoiceprintAudio.prepare(samples: samples) else { return nil }
        var output = [Float](repeating: 0, count: dim)
        let written: Int32 = lock.withLock {
            prepared.samples.withUnsafeBufferPointer { input in
                guard let base = input.baseAddress else { return 0 }
                return output.withUnsafeMutableBufferPointer { dest in
                    guard let destBase = dest.baseAddress else { return 0 }
                    return MRSpeakerExtract(context, base, Int32(input.count), destBase, Int32(dim))
                }
            }
        }
        guard Int(written) == dim, let embedding = VoiceprintMath.normalize(output) else { return nil }
        return Extraction(embedding: embedding, voicedDuration: prepared.voicedDuration)
    }

    func extract(samples: [Float]) -> [Float]? {
        extractDetailed(samples: samples)?.embedding
    }
}

struct SessionSpeakerClusterer: Sendable {
    struct Assignment: Equatable, Sendable {
        let label: String
        let promotedFrom: String?
        let revision: Int
    }

    private struct Cluster: Sendable {
        var label: String
        var centroid: [Float]
        var samples: [[Float]]
        var weights: [Float]
        var hitCount: Int

        var isAutoLabel: Bool { label.hasPrefix("Speaker ") }

        func similarity(to unit: [Float]) -> Float {
            let centroidScore = VoiceprintMath.dot(centroid, unit)
            guard samples.count > 1 else { return centroidScore }
            var topSample: Float = -1
            for sample in samples {
                let score = VoiceprintMath.dot(sample, unit)
                if score > topSample { topSample = score }
            }
            // Anchor to the centroid to avoid single-linkage chaining drift across speakers.
            return max(centroidScore, 0.65 * centroidScore + 0.35 * topSample)
        }

        mutating func absorb(_ unit: [Float], weight: Float = 1.0) {
            hitCount += 1
            let clampedWeight = min(2.5, max(0.5, weight))
            if let duplicateIndex = samples.firstIndex(where: { VoiceprintMath.dot($0, unit) >= VoiceprintMath.duplicateSimilarityThreshold }) {
                weights[duplicateIndex] = max(weights[duplicateIndex], clampedWeight)
            } else if samples.count < 8 {
                samples.append(unit)
                weights.append(clampedWeight)
            } else {
                samples.removeFirst()
                weights.removeFirst()
                samples.append(unit)
                weights.append(clampedWeight)
            }
            if let updated = VoiceprintMath.weightedCentroid(of: samples, weights: weights) {
                centroid = updated
            }
        }
    }

    private struct TurnContext: Sendable {
        var label: String
        var embedding: [Float]
        var endTime: Double?
    }

    private var clusters: [Cluster] = []
    private var enrolledSessionSamples: [String: [[Float]]] = [:]
    private var enrolledSessionCentroids: [String: [Float]] = [:]
    private var nextSpeakerNumber = 1
    private var revisionCounter = 0
    private var lastTurn: TurnContext?
    private let threshold: Float
    private let maxClusters: Int

    init(threshold: Float = VoiceprintLibrary.defaultClusterThreshold, maxClusters: Int = 16) {
        self.threshold = threshold
        self.maxClusters = max(1, maxClusters)
    }

    mutating func reset() {
        clusters.removeAll(keepingCapacity: true)
        enrolledSessionSamples.removeAll(keepingCapacity: true)
        enrolledSessionCentroids.removeAll(keepingCapacity: true)
        nextSpeakerNumber = 1
        revisionCounter = 0
        lastTurn = nil
    }

    func embeddings(for label: String) -> [[Float]] {
        if let clusterSamples = clusters.first(where: { $0.label == label })?.samples, !clusterSamples.isEmpty {
            return clusterSamples
        }
        return enrolledSessionSamples[label] ?? []
    }

    mutating func renameCluster(from oldLabel: String, to newLabel: String) {
        applySpeakerRename(from: oldLabel, to: newLabel, isEnrolled: false)
    }

    mutating func applySpeakerRename(from oldLabel: String, to newLabel: String, isEnrolled: Bool) {
        if lastTurn?.label == oldLabel {
            lastTurn?.label = newLabel
        }
        if isEnrolled {
            if let index = clusters.firstIndex(where: { $0.label == oldLabel }) {
                for sample in clusters[index].samples {
                    recordEnrolledSessionSample(sample, for: newLabel)
                }
                clusters.remove(at: index)
            }
            if oldLabel != newLabel, let oldAdapted = enrolledSessionSamples.removeValue(forKey: oldLabel) {
                enrolledSessionCentroids.removeValue(forKey: oldLabel)
                for sample in oldAdapted {
                    recordEnrolledSessionSample(sample, for: newLabel)
                }
            }
            revisionCounter += 1
            return
        }
        guard let index = clusters.firstIndex(where: { $0.label == oldLabel }) else { return }
        if let existing = clusters.firstIndex(where: { $0.label == newLabel }), existing != index {
            for (sample, weight) in zip(clusters[index].samples, clusters[index].weights) {
                clusters[existing].absorb(sample, weight: weight)
            }
            clusters.remove(at: index)
        } else {
            clusters[index].label = newLabel
        }
        revisionCounter += 1
    }

    mutating func removeCluster(label: String) {
        clusters.removeAll { $0.label == label }
        if lastTurn?.label == label {
            lastTurn = nil
        }
    }

    private mutating func recordEnrolledSessionSample(_ unit: [Float], for name: String) {
        var list = enrolledSessionSamples[name] ?? []
        if !list.contains(where: { VoiceprintMath.dot($0, unit) >= VoiceprintMath.duplicateSimilarityThreshold }) {
            if list.count >= 8 {
                list.removeFirst()
            }
            list.append(unit)
            enrolledSessionSamples[name] = list
            if let updated = VoiceprintMath.centroid(of: list) {
                enrolledSessionCentroids[name] = updated
            }
        }
    }

    mutating func assign(_ embedding: [Float], enrolled: VoiceprintLibrary,
                         enrolledThreshold: Float = VoiceprintLibrary.defaultEnrolledThreshold) -> String? {
        assignDetailed(embedding, enrolled: enrolled, enrolledThreshold: enrolledThreshold)?.label
    }

    mutating func assignDetailed(
        _ embedding: [Float],
        voicedDuration: Double = 1.5,
        startTime: Double? = nil,
        endTime: Double? = nil,
        enrolled: VoiceprintLibrary,
        enrolledThreshold: Float = VoiceprintLibrary.defaultEnrolledThreshold
    ) -> Assignment? {
        guard let unit = VoiceprintMath.normalize(embedding) else { return nil }
        let sampleWeight = Float(min(2.5, max(0.6, voicedDuration)))

        let activeSpeaker: String?
        if let last = lastTurn, let start = startTime, let lastEnd = last.endTime,
           start >= lastEnd - 0.5, start - lastEnd <= 2.2 {
            activeSpeaker = last.label
        } else {
            activeSpeaker = nil
        }

        var bestIndex: Int?
        var bestRawClusterScore: Float = -1
        var bestEffectiveClusterScore: Float = -1
        for (index, cluster) in clusters.enumerated() where cluster.centroid.count == unit.count {
            let rawScore = cluster.similarity(to: unit)
            let continuityBonus: Float = (activeSpeaker == cluster.label && rawScore >= 0.33) ? 0.04 : 0
            let effective = rawScore + continuityBonus
            if effective > bestEffectiveClusterScore {
                bestEffectiveClusterScore = effective
                bestRawClusterScore = rawScore
                bestIndex = index
            }
        }

        if let enrolledMatch = enrolled.matchBest(
            unit,
            threshold: enrolledThreshold,
            activeSpeaker: activeSpeaker,
            voicedDuration: voicedDuration,
            sessionCentroids: enrolledSessionCentroids
        ) {
            let name = enrolledMatch.speaker.name
            let beatsUnknownCluster = enrolledMatch.score >= enrolledThreshold
                || enrolledMatch.score >= bestRawClusterScore - 0.03
            if beatsUnknownCluster {
                if enrolledMatch.score >= enrolledThreshold - 0.02, voicedDuration >= 0.85 {
                    recordEnrolledSessionSample(unit, for: name)
                    revisionCounter += 1
                } else if enrolledSessionSamples[name] == nil {
                    recordEnrolledSessionSample(unit, for: name)
                    revisionCounter += 1
                }
                lastTurn = TurnContext(label: name, embedding: unit, endTime: endTime ?? startTime)
                return Assignment(label: name, promotedFrom: nil, revision: revisionCounter)
            }
        }

        if let bestIndex {
            let target = clusters[bestIndex]
            // A 1-sample cluster compares two noisy utterances directly (E[cos] ≈ cos^2 θ), so its initial bar is slightly lower.
            var effectiveThreshold = target.samples.count == 1 ? max(0.36, threshold - 0.04) : threshold
            if voicedDuration < 1.0 {
                effectiveThreshold = max(0.34, effectiveThreshold - 0.04)
            }

            if bestEffectiveClusterScore >= effectiveThreshold {
                let shouldAbsorb = target.samples.count < 3
                    || (bestRawClusterScore >= effectiveThreshold + 0.03 && voicedDuration >= 0.80)
                if shouldAbsorb {
                    clusters[bestIndex].absorb(unit, weight: sampleWeight)
                    revisionCounter += 1
                } else {
                    clusters[bestIndex].hitCount += 1
                }

                // Once a provisional auto-cluster accumulates >= 2 samples, its denoised centroid can confidently resolve to an enrolled speaker.
                if clusters[bestIndex].isAutoLabel,
                   clusters[bestIndex].samples.count >= 2,
                   let promoted = enrolled.matchBest(
                       clusters[bestIndex].centroid,
                       threshold: enrolledThreshold - 0.02,
                       voicedDuration: 2.5,
                       sessionCentroids: enrolledSessionCentroids
                   ),
                   enrolled.speakers.count == 1 || promoted.margin >= 0.07 {
                    let oldLabel = clusters[bestIndex].label
                    let newName = promoted.speaker.name
                    for sample in clusters[bestIndex].samples {
                        recordEnrolledSessionSample(sample, for: newName)
                    }
                    clusters.remove(at: bestIndex)
                    revisionCounter += 1
                    lastTurn = TurnContext(label: newName, embedding: unit, endTime: endTime ?? startTime)
                    return Assignment(label: newName, promotedFrom: oldLabel, revision: revisionCounter)
                }

                let assignedLabel = clusters[bestIndex].label
                lastTurn = TurnContext(label: assignedLabel, embedding: unit, endTime: endTime ?? startTime)
                return Assignment(label: assignedLabel, promotedFrom: nil, revision: revisionCounter)
            }
        }

        // Very short active-turn continuations should not spawn noisy singleton clusters.
        if voicedDuration < 0.90,
           let last = lastTurn,
           let start = startTime,
           let lastEnd = last.endTime,
           start >= lastEnd - 0.2,
           start - lastEnd <= 1.2,
           last.embedding.count == unit.count,
           VoiceprintMath.dot(last.embedding, unit) >= 0.30 {
            lastTurn = TurnContext(label: last.label, embedding: last.embedding, endTime: endTime ?? start)
            return Assignment(label: last.label, promotedFrom: nil, revision: revisionCounter)
        }

        if clusters.count >= maxClusters {
            if bestRawClusterScore < threshold - 0.06,
               let staleIndex = clusters.firstIndex(where: { $0.isAutoLabel && $0.samples.count == 1 && $0.hitCount <= 1 }) {
                clusters.remove(at: staleIndex)
            } else if let bestIndex {
                let assignedLabel = clusters[bestIndex].label
                lastTurn = TurnContext(label: assignedLabel, embedding: unit, endTime: endTime ?? startTime)
                return Assignment(label: assignedLabel, promotedFrom: nil, revision: revisionCounter)
            }
        }

        let label = "Speaker \(nextSpeakerNumber)"
        nextSpeakerNumber += 1
        revisionCounter += 1
        clusters.append(Cluster(label: label, centroid: unit, samples: [unit], weights: [sampleWeight], hitCount: 1))
        lastTurn = TurnContext(label: label, embedding: unit, endTime: endTime ?? startTime)
        return Assignment(label: label, promotedFrom: nil, revision: revisionCounter)
    }
}

final class VoiceprintMatcher: @unchecked Sendable {
    struct Identification: Sendable {
        let label: String
        let clusterEmbeddings: [[Float]]
        let promotedFrom: String?
        let revision: Int
    }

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

    static func makeIfReady(library: VoiceprintLibrary? = nil,
                            profileURL: URL = MurrPaths.voiceprint,
                            modelURL: URL = ModelAssets.voiceprintModelURL) -> VoiceprintMatcher? {
        guard let extractor = try? VoiceprintExtractor(modelURL: modelURL) else { return nil }
        let loaded = library ?? VoiceprintStore.load(from: profileURL)
        return VoiceprintMatcher(library: loaded, extractor: extractor)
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
                clusterer.applySpeakerRename(from: oldLabel, to: newLabel, isEnrolled: true)
            } else {
                clusterer.applySpeakerRename(from: oldLabel, to: newLabel, isEnrolled: false)
            }
        }
    }

    func identify(samples: [Float], startTime: Double? = nil, endTime: Double? = nil) -> Identification? {
        guard let extracted = extractor.extractDetailed(samples: samples) else { return nil }
        return lock.withLock {
            guard let assignment = clusterer.assignDetailed(
                extracted.embedding,
                voicedDuration: extracted.voicedDuration,
                startTime: startTime,
                endTime: endTime,
                enrolled: library,
                enrolledThreshold: enrolledThreshold
            ) else {
                return nil
            }
            let samples = clusterer.embeddings(for: assignment.label)
            return Identification(
                label: assignment.label,
                clusterEmbeddings: samples.isEmpty ? [extracted.embedding] : samples,
                promotedFrom: assignment.promotedFrom,
                revision: assignment.revision
            )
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
        let window = min(total, Int(Double(AudioFrame.rate) * 2.4))
        let midStart = max(0, (total - window) / 2)
        let tailStart = max(0, total - window)
        return [
            samples, // Full 5s anchor for low-variance global statistics
            Array(samples[0..<window]),
            Array(samples[midStart..<(midStart + window)]),
            Array(samples[tailStart..<total])
        ]
    }
}
