import CoreMedia
import Foundation
import Testing

struct SeededValues: RandomNumberGenerator {
    var state: UInt64

    init(_ seed: Int) { state = UInt64(seed) }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }
}

@Test(arguments: Array(0..<128))
func handoffPartitionsSamplesAtTheRequestedTime(seed: Int) async {
    var random = SeededValues(seed)
    let sampleCount = Int.random(in: 2...400, using: &random)
    let clock = seed == 0 ? 0.27 : Double.random(in: 0.01...10_000, using: &random)
    let boundary = seed == 0 ? 1 : Int.random(in: 1..<sampleCount, using: &random)
    let samples = (0..<sampleCount).map(Float.init)
    let frame = AudioFrame(track: .system, time: clock, samples: samples)
    let boundaryTime = clock + Double(boundary) / Double(AudioFrame.rate)
    let cutover = seed.isMultiple(of: 3) ? boundaryTime : seed.isMultiple(of: 2) ? boundaryTime.nextUp : boundaryTime.nextDown
    let split = samples.indices.first { clock + Double($0) / Double(AudioFrame.rate) >= cutover } ?? sampleCount
    let shared = UUID()
    let oldOnly = UUID()
    let newOnly = UUID()
    let route = AudioRoute()
    let old = route.activate([shared, oldOnly], at: 0)
    let new = route.activate([shared, newOnly], at: cutover)
    #expect(new.cutover == cutover)
    #expect(route.publish(frame, from: shared))
    #expect(route.publish(frame, from: oldOnly))
    #expect(route.publish(frame, from: newOnly))
    route.finish()

    let oldFrames = await audioFrames(in: old.stream)
    let newFrames = await audioFrames(in: new.stream)
    #expect(oldFrames.map(\.samples) == Array(repeating: Array(samples[..<split]), count: 2))
    let tail = Array(samples[split...])
    #expect(newFrames.map(\.samples) == (tail.isEmpty ? [] : Array(repeating: tail, count: 2)))
    #expect(newFrames.allSatisfy { $0.time >= 0 && $0.time < 1 / Double(AudioFrame.rate) + 0.000_000_01 })
}

@Test(arguments: Array(0..<24))
func handoffDoesNotReassignAlreadyDeliveredSamples(seed: Int) async {
    var random = SeededValues(seed)
    let count = Int.random(in: 1...1024, using: &random)
    let endpoint = UUID()
    let route = AudioRoute()
    let old = route.activate([endpoint], at: 0)
    let frame = AudioFrame(track: .system, time: 1.25, samples: Array(repeating: 1, count: count))
    #expect(route.publish(frame, from: endpoint))
    let new = route.activate([endpoint], at: frame.time)
    #expect(new.cutover == frame.time + frame.duration)
    route.retirePrevious(for: new.id)
    #expect(route.publish(AudioFrame(track: .system, time: new.cutover, samples: [2, 3]), from: endpoint))
    route.finish()
    #expect(await audioFrames(in: old.stream).map(\.samples) == [frame.samples])
    #expect(await audioFrames(in: new.stream).map(\.samples) == [[2, 3]])
}

@Test(arguments: Array(0..<24))
func olderRetirementCannotCloseTheLatestHandoff(seed: Int) async {
    let endpoint = UUID()
    let route = AudioRoute()
    let clock = Double(seed)
    _ = route.activate([endpoint], at: clock)
    let previous = route.activate([endpoint], at: clock + 1)
    let current = route.activate([endpoint], at: clock + 2)
    route.retirePrevious(for: previous.id)
    #expect(route.publish(AudioFrame(track: .system, time: clock + 1.5, samples: [1]), from: endpoint))
    route.retirePrevious(for: current.id)
    #expect(route.publish(AudioFrame(track: .system, time: clock + 2, samples: [2]), from: endpoint))
    route.finish()
    #expect(await audioFrames(in: previous.stream).map(\.samples) == [[1]])
    #expect(await audioFrames(in: current.stream).map(\.samples) == [[2]])
}

@Test(arguments: Array(0..<24))
func droppedSilenceCannotAdvanceTheHandoff(seed: Int) async throws {
    let endpoint = UUID()
    let route = AudioRoute()
    let clock = Double(seed)
    let old = route.activate([endpoint], at: clock)
    let frame = AudioFrame(track: .system, time: clock, samples: [1])
    var enqueued = 0
    while enqueued < 1_024, route.publish(frame, from: endpoint) { enqueued += 1 }
    try #require(enqueued < 1_024)
    route.flushSilence(track: .system, duration: 1.05)
    let new = route.activate([endpoint], at: clock)
    #expect(new.cutover == clock + frame.duration)
    route.finish()
    #expect(await audioFrames(in: old.stream).count == enqueued)
}

@Test(arguments: Array(0..<64))
func quietSystemSpeechWakesAndSilenceResetsGate(seed: Int) {
    var random = SeededValues(seed)
    let amplitude = Float.random(in: 0.00016...0.00080, using: &random)
    let count = Int.random(in: 100...1024, using: &random)
    var system = VoiceGate()
    var microphone = VoiceGate()
    let quiet = (0..<count).map { $0.isMultiple(of: 2) ? amplitude : -amplitude }
    let systemFrame = AudioFrame(track: .system, time: 0, samples: quiet)
    let micFrame = AudioFrame(track: .microphone, time: 0, samples: quiet)
    let (first, wake) = system.process(systemFrame)
    #expect(first.voiced)
    #expect(wake == true)
    #expect(microphone.process(micFrame).1 == nil)
    var transitions: [Bool] = []
    for chunk in 0...(AudioFrame.rate / count + 1) {
        let time = Double((chunk + 1) * count) / Double(AudioFrame.rate)
        let silence = AudioFrame(track: .system, time: time, samples: Array(repeating: 0, count: count))
        if let change = system.process(silence).1 { transitions.append(change) }
    }
    #expect(transitions == [false])
    #expect(system.process(systemFrame).1 == true)
}

private func audioFrames(in stream: AsyncStream<CaptureEvent>) async -> [AudioFrame] {
    var frames: [AudioFrame] = []
    for await event in stream {
        if case .frame(let frame) = event { frames.append(frame) }
    }
    return frames
}

@Test(arguments: Array(0..<36))
func convertedAnalyzerBuffersNeverOverlapAndPreserveGaps(seed: Int) {
    var random = SeededValues(seed)
    let rate: CMTimeScale = [16_000, 22_050, 44_100, 48_000][seed % 4]
    var previousEnd = CMTime(value: 0, timescale: rate)
    for _ in 0..<48 {
        let clockJitter = Int64.random(in: -2...15, using: &random)
        let clock = previousEnd.value + clockJitter
        let frames = UInt32.random(in: 1...8192, using: &random)
        let time = Double(clock) / Double(rate)
        let requested = CMTime(seconds: time, preferredTimescale: rate)
        let range = SpeechRecognizer.analyzerTimeRange(at: time, after: previousEnd, frameCount: frames, rate: rate)
        #expect(range.start >= previousEnd)
        #expect(range.start == (requested > previousEnd ? requested : previousEnd))
        #expect(range.end.value == range.start.value + Int64(frames))
        previousEnd = range.end
    }
}

@Test
func microphoneNoiseGateRejectsDistantSoundAndRespectsCustomThreshold() {
    func voiceTone(amplitude: Float, count: Int = 512) -> [Float] {
        // ~312 Hz speech-like fundamental (low ZCR ~0.04, low crest factor ~1.41).
        (0..<count).map { i in amplitude * sin(2 * .pi * 312.0 * Float(i) / Float(AudioFrame.rate)) }
    }

    var gate = VoiceGate()
    let distant = voiceTone(amplitude: 0.015) // RMS ~0.0106 (-39.5 dBFS, beyond ~3 m)
    let nearby = voiceTone(amplitude: 0.064)  // RMS ~0.045 (-26.9 dBFS, within ~1-3 m)

    // 1. Distant speech is rejected even when sustained.
    for i in 0..<8 {
        let (result, wake) = gate.process(AudioFrame(track: .microphone, time: Double(i) * 0.032, samples: distant))
        #expect(!result.voiced)
        #expect(wake == nil)
    }

    // 2. Impulsive click/tap (high crest factor) is rejected.
    var click = [Float](repeating: 0.001, count: 512)
    click[100] = 0.65
    #expect(VoiceGate.isLikelyMicrophoneNoise(samples: click, rms: 0.029, minimum: gate.microphoneMinimumRMS))

    // 3. High zero-crossing hiss/friction is rejected.
    let hiss = (0..<512).map { $0.isMultiple(of: 2) ? Float(0.05) : Float(-0.05) }
    #expect(VoiceGate.isLikelyMicrophoneNoise(samples: hiss, rms: 0.05, minimum: gate.microphoneMinimumRMS))

    // 4. Brief 64ms burst does not wake the gate due to attack hold.
    let (burst1, wake1) = gate.process(AudioFrame(track: .microphone, time: 0.300, samples: nearby))
    let (burst2, wake2) = gate.process(AudioFrame(track: .microphone, time: 0.332, samples: nearby))
    #expect(!burst1.voiced && wake1 == nil)
    #expect(!burst2.voiced && wake2 == nil)

    // 5. Silero VAD rejection overrides loud non-speech sounds.
    for i in 0..<8 {
        let (rejected, wake) = gate.process(
            AudioFrame(track: .microphone, time: 0.500 + Double(i) * 0.032, samples: nearby),
            neuralVadDetected: false
        )
        #expect(!rejected.voiced)
        #expect(wake == nil)
    }

    // 6. Sustained nearby speech (>= 0.18s) wakes the gate.
    var woke = false
    for i in 0..<8 {
        let (result, wake) = gate.process(
            AudioFrame(track: .microphone, time: 1.000 + Double(i) * 0.032, samples: nearby),
            neuralVadDetected: true
        )
        if wake == true {
            woke = true
            #expect(result.voiced)
        }
    }
    #expect(woke)

    // 7. Raising the threshold to -22 dB (~0.079 RMS) filters out 0.045 RMS as well.
    gate.microphoneMinimumRMS = VoiceGate.rms(fromDecibels: -22)
    let (filteredResult, _) = gate.process(AudioFrame(track: .microphone, time: 1.500, samples: nearby), neuralVadDetected: true)
    #expect(!filteredResult.voiced)

    // 8. Lowering the threshold to -45 dB (~0.0056 RMS) allows the quiet distant signal.
    gate.microphoneMinimumRMS = VoiceGate.rms(fromDecibels: -45)
    let (allowedResult, _) = gate.process(AudioFrame(track: .microphone, time: 1.532, samples: distant), neuralVadDetected: true)
    #expect(allowedResult.voiced)
}
