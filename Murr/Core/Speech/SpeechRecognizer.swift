@preconcurrency import AVFoundation
@preconcurrency import Speech
import Foundation
import OSLog
import CoreMedia

struct RecognitionOptions: Sendable {
    let language: String
    let engine: SpeechEngine
    let model: SpeechModel
    let lowLatency: Bool
}

enum RecognitionSetup: Sendable {
    case analyzer(String), legacy(String), segmented(SpeechModel, String)

    static func choose(_ options: RecognitionOptions, models: ModelAssets) async throws -> Self {
        let language = options.language
        let senseSupports = language == "auto" || SenseVoiceDecoder.languages.contains(LanguageChoice.base(language))

        if options.engine == .senseVoice {
            guard senseSupports else { throw MurrError("SenseVoice supports Chinese, Cantonese, English, Japanese, and Korean.") }
            guard await models.installed(.senseVoice) else { throw MurrError("Download SenseVoiceSmall in Models.") }
            return .segmented(.senseVoice, language)
        }
        if options.engine == .apple, language == "auto" {
            throw MurrError("Choose a source language for Apple Speech.")
        }
        if options.engine != .whisper, language != "auto",
           #available(macOS 26.0, *), let module = await AppleSpeechAssets.module(for: language),
           await AssetInventory.status(forModules: [module]) == .installed {
            return .analyzer(language)
        }
        if options.engine == .automatic, senseSupports, await models.installed(.senseVoice) {
            return .segmented(.senseVoice, language)
        }
        if options.engine != .apple, options.model != .senseVoice || senseSupports, await models.installed(options.model) {
            if LanguageChoice.base(language) != "yue" || options.model == .turbo {
                return .segmented(options.model, language)
            }
        }
        if options.engine == .whisper {
            throw MurrError(LanguageChoice.base(language) == "yue" && options.model == .tiny
                            ? "For Cantonese, download Large v3 Turbo in Models, or use SenseVoice."
                            : "Download the selected Whisper model in Models.")
        }
        if language == "auto" {
            throw MurrError("Download SenseVoiceSmall or a Whisper model in Models for automatic language detection.")
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "yue-HK" ? "zh-HK" : language)),
              recognizer.supportsOnDeviceRecognition else {
            throw MurrError("No local speech model is available for this language. Open Models to install one.")
        }
        let access = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard access == .authorized else { throw MurrError("Allow Speech Recognition for Murr in System Settings.") }
        return .legacy(language)
    }
}

enum RecognitionEvent: Sendable {
    case draft(Caption)
    case clearDraft(at: Double, finished: Bool)
    case final(Caption)
}

struct SpeechFrame: Sendable {
    let frame: AudioFrame
    let voiced: Bool
    var beginsArchive = false
}

enum SpeechRecognizer {
    private static let signposter = OSSignposter(subsystem: "org.hellokar.Murr", category: "Recognition")

    @concurrent static func run(_ setup: RecognitionSetup, lowLatency: Bool, frames: AsyncStream<SpeechFrame>,
                                emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        switch setup {
        case .analyzer(let language):
            guard #available(macOS 26.0, *) else { throw MurrError("SpeechAnalyzer requires macOS 26.") }
            try await runAnalyzer(language: language, lowLatency: lowLatency, frames: frames, emit: emit)
        case .legacy(let language):
            try await runLegacy(language: language, frames: frames, emit: emit)
        case .segmented(let model, let language):
            try await runSegmented(model: model, language: language, lowLatency: lowLatency, frames: frames, emit: emit)
        }
    }

    @available(macOS 26.0, *)
    private static func runAnalyzer(language: String, lowLatency: Bool, frames: AsyncStream<SpeechFrame>,
                                    emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        guard let module = await AppleSpeechAssets.module(for: language, lowLatency: lowLatency),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw MurrError("Apple Speech could not configure the local language model.")
        }
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        let inputs = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(160))
        let started = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in started.stream {
                    try await readResults(module, language: language, emit: emit)
                    break
                }
            }
            group.addTask {
                defer { started.continuation.finish() }
                try await feedAnalyzer(analyzer, format: format, lowLatency: lowLatency, frames: frames, input: inputs.stream,
                                       output: inputs.continuation, started: started.continuation)
            }
            do {
                while try await group.next() != nil {}
            } catch {
                inputs.continuation.finish()
                group.cancelAll()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
    }

    @available(macOS 26.0, *)
    private static func feedAnalyzer(_ analyzer: SpeechAnalyzer, format: AVAudioFormat, lowLatency: Bool,
                                     frames: AsyncStream<SpeechFrame>,
                                     input: AsyncStream<AnalyzerInput>, output: AsyncStream<AnalyzerInput>.Continuation,
                                     started: AsyncStream<Void>.Continuation) async throws {
        let converter = try AnalyzerPCMConverter(format: format)
        var tail = 0.0
        let holdTail = lowLatency ? 0.42 : 0.65
        let sampleRate = format.sampleRate.rounded()
        guard sampleRate.isFinite, sampleRate > 0, sampleRate <= Double(CMTimeScale.max) else {
            throw MurrError("Apple Speech returned an unsupported audio time scale.")
        }
        let rate = CMTimeScale(sampleRate)
        let sample = CMTime(value: 1, timescale: rate)
        var lastEnd: CMTime?
        for await value in frames {
            try Task.checkCancellation()
            let frame = value.frame
            if value.beginsArchive, let lastEnd {
                try await analyzer.finalize(through: lastEnd - sample)
                tail = 0
            }
            if value.voiced { tail = holdTail }
            guard tail > 0 else { continue }
            tail -= frame.duration
            let converted = try converter.convert(frame.samples)
            guard converted.frameLength > 0 else { continue }
            if lastEnd == nil {
                try await analyzer.start(inputSequence: input)
                started.yield(())
            }
            let range = analyzerTimeRange(at: frame.time, after: lastEnd, frameCount: converted.frameLength, rate: rate)
            switch output.yield(AnalyzerInput(buffer: converted, bufferStartTime: range.start)) {
            case .enqueued: break
            case .dropped: throw MurrError("Recognition fell behind the capture stream. Try a lighter model.")
            case .terminated: throw MurrError("Apple Speech ended before the audio stream finished.")
            @unknown default: throw MurrError("Apple Speech could not accept audio.")
            }
            lastEnd = range.end
            if tail <= 0 { try await analyzer.finalize(through: range.end - sample) }
        }
        output.finish()
        if lastEnd != nil {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        }
    }

    static func analyzerTimeRange(at time: Double, after lastEnd: CMTime?, frameCount: AVAudioFrameCount,
                                  rate: CMTimeScale) -> CMTimeRange {
        let requested = CMTime(seconds: time, preferredTimescale: rate)
        // Use the converted buffer's actual length while preserving gaps in the input clock.
        let start = lastEnd.map { CMTimeMaximum($0, requested) } ?? requested
        return CMTimeRange(start: start, duration: CMTime(value: Int64(frameCount), timescale: rate))
    }

    @available(macOS 26.0, *)
    private static func readResults(_ module: any SpeechModule, language: String,
                                    emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        if let module = module as? SpeechTranscriber {
            for try await result in module.results {
                try await emitNative(String(result.text.characters), range: result.range, final: result.isFinal, language: language, emit: emit)
            }
        } else if let module = module as? DictationTranscriber {
            for try await result in module.results {
                try await emitNative(String(result.text.characters), range: result.range, final: result.isFinal, language: language, emit: emit)
            }
        }
    }

    private static func emitNative(_ text: String, range: CMTimeRange, final: Bool, language: String,
                                   emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, range.start.seconds.isFinite, range.end.seconds.isFinite else { return }
        let start = max(0, range.start.seconds)
        let caption = Caption(start: start, end: max(start, range.end.seconds), original: text, sourceLanguage: language)
        try await emit(final ? .final(caption) : .draft(caption))
    }

    private static func runSegmented(model: SpeechModel, language: String, lowLatency: Bool, frames: AsyncStream<SpeechFrame>,
                                   emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        var decoder: (any PhraseDecoder)?
        let firstDraftSamples: Int
        let interimStepSamples: Int
        switch model {
        case .senseVoice:
            firstDraftSamples = lowLatency ? 3_680 : 6_400
            interimStepSamples = lowLatency ? 4_000 : 8_800
        case .tiny:
            firstDraftSamples = lowLatency ? 5_600 : 9_600
            interimStepSamples = lowLatency ? 6_400 : 11_200
        case .turbo:
            firstDraftSamples = 11_200
            interimStepSamples = 12_800
        }
        let allowInterim = model != .turbo || lowLatency
        var phrase = PhraseAccumulator(
            firstDraftSamples: firstDraftSamples,
            interimStepSamples: interimStepSamples,
            silenceThreshold: lowLatency ? 4_480 : 6_720
        )
        for await value in frames {
            try Task.checkCancellation()
            if value.beginsArchive, let completed = phrase.split() {
                let activeDecoder = try decoder ?? makeDecoder(model, language: language)
                decoder = activeDecoder
                try await decode(completed, with: activeDecoder, language: language, emit: emit)
            }
            guard let work = phrase.add(value, interim: allowInterim) else { continue }
            if decoder == nil { decoder = try makeDecoder(model, language: language) }
            if let decoder { try await decode(work, with: decoder, language: language, emit: emit) }
        }
        if let work = phrase.complete() {
            let decoder = try decoder ?? makeDecoder(model, language: language)
            try await decode(work, with: decoder, language: language, emit: emit)
        }
    }

    private static func makeDecoder(_ model: SpeechModel, language: String) throws -> any PhraseDecoder {
        if model == .senseVoice { return try SenseVoiceDecoder(language: language) }
        return try WhisperDecoder(model: model, preferGPU: model == .turbo)
    }

    private static func decode(_ work: SpeechPhrase, with decoder: any PhraseDecoder, language: String,
                               emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        let interval = signposter.beginInterval("Decode Phrase", id: signposter.makeSignpostID())
        let captions = try decoder.decode(work, language: language)
        signposter.endInterval("Decode Phrase", interval)
        if work.final {
            for caption in captions { try await emit(.final(caption)) }
            try await emit(.clearDraft(at: work.start, finished: true))
        } else if let first = captions.first {
            let end = captions.map(\.end).max() ?? first.end
            try await emit(.draft(Caption(start: work.start, end: end,
                                          original: captions.map(\.original).joined(separator: " "),
                                          sourceLanguage: first.sourceLanguage)))
        } else {
            try await emit(.clearDraft(at: work.start, finished: false))
        }
    }

    private static let pcm16kFormat = AVAudioFormat(standardFormatWithSampleRate: Double(AudioFrame.rate), channels: 1)

    private static func runLegacy(language: String, frames: AsyncStream<SpeechFrame>,
                                  emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "yue-HK" ? "zh-HK" : language)),
              recognizer.supportsOnDeviceRecognition else { throw MurrError("The on-device speech model is unavailable.") }
        var phrase = PhraseAccumulator(firstDraftSamples: 6_400, interimStepSamples: 7_200, silenceThreshold: 5_600)
        for await value in frames {
            try Task.checkCancellation()
            if value.beginsArchive, let completed = phrase.split() {
                try await recognizeLegacy(completed, with: recognizer, language: language, emit: emit)
            }
            guard let work = phrase.add(value, interim: true) else { continue }
            try await recognizeLegacy(work, with: recognizer, language: language, emit: emit)
        }
        if let work = phrase.complete() { try await recognizeLegacy(work, with: recognizer, language: language, emit: emit) }
    }

    private static func recognizeLegacy(_ phrase: SpeechPhrase, with recognizer: SFSpeechRecognizer, language: String,
                                        emit: @escaping @Sendable (RecognitionEvent) async throws -> Void) async throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.append(try makeBuffer(phrase.samples))
        request.endAudio()
        let results = AsyncThrowingStream<String, any Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                results.continuation.yield(result.bestTranscription.formattedString)
                results.continuation.finish()
            } else if let error {
                if (error as NSError).code == 1110 { results.continuation.finish() }
                else { results.continuation.finish(throwing: error) }
            }
        }
        defer { task.cancel() }
        for try await text in results.stream where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let end = phrase.start + Double(phrase.samples.count) / Double(AudioFrame.rate)
            if phrase.final {
                try await emit(.final(Caption(start: phrase.start, end: end, original: text, sourceLanguage: language)))
            } else {
                try await emit(.draft(Caption(start: phrase.start, end: end, original: text, sourceLanguage: language)))
            }
        }
        if phrase.final { try await emit(.clearDraft(at: phrase.start, finished: true)) }
    }

    private static func makeBuffer(_ samples: [Float]) throws -> AVAudioPCMBuffer {
        guard let format = pcm16kFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let target = buffer.floatChannelData?[0] else { throw MurrError("Could not prepare audio for speech recognition.") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { target.update(from: base, count: source.count) }
        }
        return buffer
    }
}

protocol PhraseDecoder {
    func decode(_ phrase: SpeechPhrase, language: String) throws -> [Caption]
}

struct SpeechPhrase {
    let start: Double
    var samples: [Float]
    let final: Bool
}

struct PhraseAccumulator {
    static let leadCapacity = 2_400
    static let minimumVoicedSamples = 2_080

    private var leadRing = [Float](repeating: 0, count: leadCapacity)
    private var leadWrite = 0
    private var leadCount = 0
    private var samples: [Float] = []
    private var start = 0.0
    private var silence = 0
    private let firstDraftSamples: Int
    private let interimStepSamples: Int
    private let silenceThreshold: Int
    private var nextInterim: Int

    init(firstDraftSamples: Int = 6_400, interimStepSamples: Int = 7_200, silenceThreshold: Int = 5_600) {
        self.firstDraftSamples = firstDraftSamples
        self.interimStepSamples = interimStepSamples
        self.silenceThreshold = silenceThreshold
        self.nextInterim = firstDraftSamples
    }

    mutating func add(_ value: SpeechFrame, interim: Bool) -> SpeechPhrase? {
        let frame = value.frame
        if samples.isEmpty {
            guard value.voiced else {
                appendLead(frame.samples)
                return nil
            }
            start = max(0, frame.time - Double(leadCount) / Double(AudioFrame.rate))
            drainLeadIntoSamples()
        }
        samples.append(contentsOf: frame.samples)
        silence = value.voiced ? 0 : silence + frame.samples.count
        let effectiveSilence = samples.count >= 40_000 ? min(silenceThreshold, 2_880) : silenceThreshold
        if silence >= effectiveSilence || samples.count >= 60_800 { return complete() }
        // Guarding interim drafts on minimumVoicedSamples guarantees complete() can never discard an already-emitted draft.
        if interim, samples.count >= nextInterim, samples.count - silence >= Self.minimumVoicedSamples {
            nextInterim = samples.count + interimStepSamples
            return SpeechPhrase(start: start, samples: samples, final: false)
        }
        return nil
    }

    mutating func split() -> SpeechPhrase? {
        leadCount = 0
        leadWrite = 0
        return complete()
    }

    mutating func complete() -> SpeechPhrase? {
        defer {
            samples.removeAll(keepingCapacity: true)
            silence = 0
            nextInterim = firstDraftSamples
        }
        guard samples.count - silence >= Self.minimumVoicedSamples else { return nil }
        if silence > Self.leadCapacity { samples.removeLast(silence - Self.leadCapacity) }
        return SpeechPhrase(start: start, samples: samples, final: true)
    }

    private mutating func appendLead(_ input: [Float]) {
        guard !input.isEmpty else { return }
        let cap = Self.leadCapacity
        if input.count >= cap {
            leadRing.replaceSubrange(0..<cap, with: input[(input.count - cap)...])
            leadWrite = 0
            leadCount = cap
            return
        }
        let firstChunk = min(input.count, cap - leadWrite)
        leadRing.replaceSubrange(leadWrite..<(leadWrite + firstChunk), with: input[0..<firstChunk])
        let remaining = input.count - firstChunk
        if remaining > 0 {
            leadRing.replaceSubrange(0..<remaining, with: input[firstChunk..<input.count])
        }
        leadWrite = (leadWrite + input.count) % cap
        leadCount = min(cap, leadCount + input.count)
    }

    private mutating func drainLeadIntoSamples() {
        guard leadCount > 0 else { return }
        let cap = Self.leadCapacity
        let readStart = (leadWrite - leadCount + cap) % cap
        let firstChunk = min(leadCount, cap - readStart)
        samples.reserveCapacity(leadCount + 1_024)
        samples.append(contentsOf: leadRing[readStart..<(readStart + firstChunk)])
        if leadCount > firstChunk {
            samples.append(contentsOf: leadRing[0..<(leadCount - firstChunk)])
        }
        leadCount = 0
        leadWrite = 0
    }
}

private final class AnalyzerPCMConverter {
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat
    private let feed = ConverterFeed()
    private var scratchInput: AVAudioPCMBuffer?

    init(format: AVAudioFormat) throws {
        guard let input = AVAudioFormat(standardFormatWithSampleRate: Double(AudioFrame.rate), channels: 1) else {
            throw MurrError("Could not configure the Apple Speech audio format.")
        }
        self.inputFormat = input
        self.format = format
        if input == format {
            self.converter = nil
        } else {
            guard let converter = AVAudioConverter(from: input, to: format) else {
                throw MurrError("Could not configure the Apple Speech audio format.")
            }
            converter.primeMethod = .none
            self.converter = converter
        }
    }

    func convert(_ samples: [Float]) throws -> AVAudioPCMBuffer {
        let count = AVAudioFrameCount(samples.count)
        guard let converter else {
            guard let output = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: count),
                  let target = output.floatChannelData?[0] else {
                throw MurrError("Could not prepare audio for speech recognition.")
            }
            output.frameLength = count
            samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress { target.update(from: base, count: source.count) }
            }
            return output
        }

        let input: AVAudioPCMBuffer
        if let scratch = scratchInput, scratch.frameCapacity >= count {
            input = scratch
        } else {
            guard let fresh = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: max(count, 2_048)) else {
                throw MurrError("Could not prepare audio for speech recognition.")
            }
            scratchInput = fresh
            input = fresh
        }
        guard let target = input.floatChannelData?[0] else {
            throw MurrError("Could not prepare audio for speech recognition.")
        }
        input.frameLength = count
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { target.update(from: base, count: source.count) }
        }

        let capacity = AVAudioFrameCount(ceil(Double(count) * format.sampleRate / inputFormat.sampleRate) + 8)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw MurrError("Could not allocate the Apple Speech audio buffer.")
        }
        feed.reset(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in self.feed.read(state) }
        if status == .error { throw error ?? MurrError("Could not convert Apple Speech audio.") }
        return output
    }
}
