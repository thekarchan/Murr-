import Accelerate
import Foundation
import os

// The lock is used by the drain queues, never by a hardware render callback.
final class AudioRoute: Sendable {
    private struct Output {
        let id: UUID
        var endpoints: Set<UUID>
        let start: Double
        var lastEnd: Double
        let continuation: AsyncStream<CaptureEvent>.Continuation

        mutating func publish(_ frame: AudioFrame, before end: Double = .infinity) -> Bool {
            let rate = Double(AudioFrame.rate)
            let lower = index(at: start, frame: frame)
            let upper = index(at: end, frame: frame)
            guard lower < upper else { return true }
            let samples = lower == 0 && upper == frame.samples.count ? frame.samples : Array(frame.samples[lower..<upper])
            let time = max(0, frame.time - start + Double(lower) / rate)
            let routed = AudioFrame(track: frame.track, time: time, samples: samples)
            switch continuation.yield(.frame(routed)) {
            case .enqueued:
                lastEnd = max(lastEnd, frame.time + Double(upper) / rate)
                return true
            case .dropped:
                return false
            case .terminated:
                return true
            @unknown default:
                return false
            }
        }

        private func index(at time: Double, frame: AudioFrame) -> Int {
            let count = frame.samples.count
            guard count > 0, time > frame.time else { return 0 }
            let rate = Double(AudioFrame.rate)
            guard time <= frame.time + Double(count - 1) / rate else { return count }
            // Compare against the same clock expression used to construct sample boundaries.
            var lower = 1
            var upper = count - 1
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if frame.time + Double(middle) / rate < time {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower
        }
    }

    private struct Routes {
        var current: Output?
        var previous: Output?
    }

    private let routes = OSAllocatedUnfairLock(initialState: Routes())

    func activate(_ endpoints: Set<UUID>, at time: Double) -> (stream: AsyncStream<CaptureEvent>, cutover: Double, id: UUID) {
        let pipe = AsyncStream<CaptureEvent>.makeStream(bufferingPolicy: .bufferingOldest(160))
        let id = UUID()
        let cutover = routes.withLock { state in
            let cutover = max(time, state.current?.lastEnd ?? 0)
            state.previous?.continuation.finish()
            state.previous = state.current
            state.current = Output(id: id, endpoints: endpoints, start: cutover, lastEnd: cutover, continuation: pipe.continuation)
            return cutover
        }
        return (pipe.stream, cutover, id)
    }

    func publish(_ frame: AudioFrame, from endpoint: UUID) -> Bool {
        routes.withLock { state in
            var previousAccepted = true
            if state.previous?.endpoints.contains(endpoint) == true {
                let cutoff = state.current?.start ?? .infinity
                previousAccepted = state.previous?.publish(frame, before: cutoff) ?? true
            }
            if state.current?.endpoints.contains(endpoint) == true {
                return state.current?.publish(frame) ?? true
            }
            return previousAccepted
        }
    }

    @discardableResult
    func send(_ event: CaptureEvent, from endpoint: UUID) -> Bool {
        routes.withLock { state in
            guard let current = state.current, current.endpoints.contains(endpoint) else { return true }
            if case .dropped = current.continuation.yield(event) { return false }
            return true
        }
    }

    func addEndpoint(_ endpoint: UUID) {
        routes.withLock { state in
            _ = state.current?.endpoints.insert(endpoint)
        }
    }

    func removeEndpoint(_ endpoint: UUID) {
        routes.withLock { state in
            _ = state.current?.endpoints.remove(endpoint)
        }
    }

    func flushSilence(track: CaptureTrack, duration: Double = 1.05) {
        let count = max(320, Int((duration * Double(AudioFrame.rate)).rounded()))
        let samples = [Float](repeating: 0, count: count)
        routes.withLock { state in
            guard let time = state.current?.lastEnd else { return }
            _ = state.current?.publish(AudioFrame(track: track, time: time, samples: samples))
        }
    }

    func retirePrevious(for id: UUID) {
        routes.withLock { state in
            guard state.current?.id == id else { return }
            state.previous?.continuation.finish()
            state.previous = nil
        }
    }

    func finish() {
        routes.withLock { state in
            state.previous?.continuation.finish()
            state.current?.continuation.finish()
            state = Routes()
        }
    }
}

final class SileroVadDetector: @unchecked Sendable {
    private let handle: OpaquePointer

    init?(libraryPath: String, modelPath: String, threshold: Float = 0.55) {
        guard let handle = MRVadCreate(libraryPath, modelPath, threshold) else { return nil }
        self.handle = handle
    }

    static func makeIfReady(threshold: Float = 0.55) -> SileroVadDetector? {
        guard let library = Bundle.main.privateFrameworksURL?.appending(path: "libsherpa-onnx-c-api.dylib") else {
            return nil
        }
        let modelURL = ModelAssets.vadModelURL
        let attributes = try? FileManager.default.attributesOfItem(atPath: modelURL.path)
        guard (attributes?[.size] as? NSNumber)?.int64Value == SileroVadModel.file.bytes else {
            return nil
        }
        return SileroVadDetector(libraryPath: library.path, modelPath: modelURL.path, threshold: threshold)
    }

    deinit {
        MRVadDestroy(handle)
    }

    func process(_ samples: [Float]) -> Bool {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return false }
            return MRVadProcess(handle, base, Int32(buffer.count)) != 0
        }
    }

    func reset() {
        MRVadReset(handle)
    }
}

struct VoiceGate {
    static let defaultMicrophoneThresholdDB: Double = -34.0
    static let microphoneThresholdDBRange: ClosedRange<Double> = -55.0 ... -15.0
    static let microphoneAttackHoldSeconds: Double = 0.18
    static let microphoneReleaseHoldSeconds: Double = 3.5

    static func clampThresholdDB(_ db: Double) -> Double {
        guard db.isFinite else { return defaultMicrophoneThresholdDB }
        return min(microphoneThresholdDBRange.upperBound, max(microphoneThresholdDBRange.lowerBound, db))
    }

    static func rms(fromDecibels db: Double) -> Float {
        Float(pow(10.0, clampThresholdDB(db) / 20.0))
    }

    static func isLikelyMicrophoneNoise(samples: [Float], rms: Float, minimum: Float) -> Bool {
        guard !samples.isEmpty, rms.isFinite, rms > 0 else { return true }
        var peak: Float = 0
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                vDSP_maxmgv(base, 1, &peak, vDSP_Length(buffer.count))
            }
        }
        // Sharp impulsive clicks/taps (keyboard, mouse, desk knocks) have a high crest factor.
        let crestFactor = peak / max(rms, 1e-6)
        if crestFactor > 7.5 && rms < minimum * 4.0 {
            return true
        }
        // High zero-crossing rate indicates broadband friction/rustling/hiss rather than voiced speech.
        if samples.count >= 16 {
            var crossings = 0
            var previous = samples[0] >= 0
            for index in 1..<samples.count {
                let current = samples[index] >= 0
                if current != previous {
                    crossings += 1
                    previous = current
                }
            }
            let zcr = Double(crossings) / Double(samples.count - 1)
            if zcr > 0.42 {
                return true
            }
        }
        return false
    }

    private struct TrackLevel {
        var floor: Float = 0.00003
        var recentPeak: Float = 0
        var floorWindow: Float = .greatestFiniteMagnitude
        var floorDuration = 0.0

        mutating func isVoiced(rms: Float, duration: Double, track: CaptureTrack, microphoneMinimum: Float) -> Bool {
            if rms.isFinite {
                recentPeak = max(rms, recentPeak * exp(-Float(duration) / 0.32))
                floorWindow = min(floorWindow, rms)
                floorDuration += duration
                if floorDuration >= 0.45 {
                    let measured = min(floorWindow, 0.023)
                    let adjustment: Float = measured < floor ? 0.6 : 0.2
                    floor += (measured - floor) * adjustment
                    floorWindow = .greatestFiniteMagnitude
                    floorDuration = 0
                }
            }
            // A process tap can carry intelligible PCM far below the acoustic noise floor of a microphone.
            let systemMinimum = min(Float(0.0015), max(0.00005, recentPeak * 0.025))
            let minimum = track == .microphone ? microphoneMinimum : systemMinimum
            return rms.isFinite && rms > max(minimum, floor * 2.5)
        }
    }

    var microphoneMinimumRMS: Float
    private var active = false
    private var restingOnUnvoiced = false
    private var digitalZeroDuration = 0.0
    private var unvoicedDuration = 0.0
    private var microphoneAttackDuration = 0.0
    private var systemLevel = TrackLevel()
    private var microphoneLevel = TrackLevel()

    init(microphoneMinimumRMS: Float = VoiceGate.rms(fromDecibels: VoiceGate.defaultMicrophoneThresholdDB)) {
        self.microphoneMinimumRMS = microphoneMinimumRMS
    }

    mutating func process(_ frame: AudioFrame, neuralVadDetected: Bool? = nil) -> (SpeechFrame, Bool?) {
        var rms: Float = 0
        frame.samples.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress { vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples.count)) }
        }

        let levelVoiced = switch frame.track {
        case .system: systemLevel.isVoiced(rms: rms, duration: frame.duration, track: .system, microphoneMinimum: microphoneMinimumRMS)
        case .microphone: microphoneLevel.isVoiced(rms: rms, duration: frame.duration, track: .microphone, microphoneMinimum: microphoneMinimumRMS)
        }

        switch frame.track {
        case .system:
            let voiced = levelVoiced
            let isDigitalSilence = !rms.isFinite || rms < 0.000015
            if isDigitalSilence {
                digitalZeroDuration += frame.duration
                if digitalZeroDuration >= 0.25 {
                    restingOnUnvoiced = false
                }
            } else {
                digitalZeroDuration = 0
            }

            if voiced {
                unvoicedDuration = 0
                restingOnUnvoiced = false
            } else {
                unvoicedDuration += frame.duration
            }

            let wakesFromSilence = !restingOnUnvoiced && rms.isFinite && rms > 0.00012
            if voiced || wakesFromSilence {
                if !active {
                    active = true
                    unvoicedDuration = 0
                    return (SpeechFrame(frame: frame, voiced: voiced), true)
                }
                if !voiced, unvoicedDuration >= 5.0 {
                    active = false
                    restingOnUnvoiced = true
                    return (SpeechFrame(frame: frame, voiced: false), false)
                }
                return (SpeechFrame(frame: frame, voiced: voiced), nil)
            }

            if active, digitalZeroDuration >= 1.0 || unvoicedDuration >= 5.0 {
                active = false
                if digitalZeroDuration < 1.0 {
                    restingOnUnvoiced = true
                }
                return (SpeechFrame(frame: frame, voiced: false), false)
            }
            return (SpeechFrame(frame: frame, voiced: voiced), nil)

        case .microphone:
            let acousticVoiced = levelVoiced && !Self.isLikelyMicrophoneNoise(samples: frame.samples, rms: rms, minimum: microphoneMinimumRMS)
            let candidateVoiced = acousticVoiced && (neuralVadDetected ?? true)
            if candidateVoiced {
                unvoicedDuration = 0
                if active {
                    return (SpeechFrame(frame: frame, voiced: true), nil)
                }
                microphoneAttackDuration += frame.duration
                if microphoneAttackDuration >= Self.microphoneAttackHoldSeconds {
                    active = true
                    microphoneAttackDuration = 0
                    return (SpeechFrame(frame: frame, voiced: true), true)
                }
                // Buffer into PhraseAccumulator's lead ring until sustained speech is confirmed.
                return (SpeechFrame(frame: frame, voiced: false), nil)
            }
            microphoneAttackDuration = 0
            unvoicedDuration += frame.duration
            if active, unvoicedDuration >= Self.microphoneReleaseHoldSeconds {
                active = false
                return (SpeechFrame(frame: frame, voiced: false), false)
            }
            return (SpeechFrame(frame: frame, voiced: false), nil)
        }
    }
}
