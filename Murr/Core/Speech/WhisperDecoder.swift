import Foundation
import whisper

final class WhisperDecoder: PhraseDecoder {
    private let context: OpaquePointer
    private var stabilizer = LanguageStabilizer(preferredHint: LanguageStabilizer.systemPreferredLanguage())
    private var lastSpeechEnd: Double = -.infinity

    init(model: SpeechModel, preferGPU: Bool) throws {
        var configuration = whisper_context_default_params()
        configuration.flash_attn = true
        configuration.use_gpu = preferGPU
        let path = ModelAssets.url(for: model).path
        guard let context = path.withCString({ whisper_init_from_file_with_params($0, configuration) }) else {
            throw MurrError("Whisper could not load its local model. Try reinstalling it in Models.")
        }
        self.context = context
    }

    deinit { whisper_free(context) }

    func resetLanguageContext() {
        stabilizer.reset()
        lastSpeechEnd = -.infinity
    }

    func decode(_ phrase: SpeechPhrase, language: String) throws -> [Caption] {
        guard !phrase.samples.isEmpty else { return [] }
        let nThreads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
        let duration = Double(phrase.samples.count) / Double(AudioFrame.rate)
        let requested = language == "auto"
            ? detectStabilizedLanguage(for: phrase, duration: duration, threads: nThreads)
            : LanguageChoice.base(language)

        var options = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        options.n_threads = nThreads
        options.print_special = false
        options.print_progress = false
        options.print_realtime = false
        options.print_timestamps = false
        options.no_context = true
        options.suppress_blank = true
        options.suppress_nst = true
        options.no_speech_thold = 0.55
        options.greedy.best_of = 1
        options.temperature_inc = 0
        let status = requested.withCString { code in
            options.language = code
            return phrase.samples.withUnsafeBufferPointer {
                whisper_full(context, options, $0.baseAddress, Int32($0.count))
            }
        }
        guard status == 0 else { throw MurrError("Local Whisper recognition failed (\(status)).") }
        let detected = whisper_lang_str(whisper_full_lang_id(context)).map { String(cString: $0) } ?? "und"
        let effectiveLanguage = language == "auto" ? (requested == "auto" ? detected : requested) : language
        let inConversation = (phrase.start - lastSpeechEnd) <= 8.0
        let captions: [Caption] = (0..<whisper_full_n_segments(context)).compactMap { index in
            guard let value = whisper_full_get_segment_text(context, index) else { return nil }
            let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let (start, end) = Self.clampedSegmentRange(
                t0: whisper_full_get_segment_t0(context, index),
                t1: whisper_full_get_segment_t1(context, index),
                duration: duration
            )
            guard end > start else { return nil }
            let noSpeechProb = whisper_full_get_segment_no_speech_prob(context, index)
            if SpeechNoiseFilter.isLikelyHallucination(
                text: text,
                duration: end - start,
                noSpeechProb: noSpeechProb,
                inActiveConversation: inConversation
            ) {
                return nil
            }
            return Caption(start: phrase.start + start, end: phrase.start + end, original: text,
                           sourceLanguage: effectiveLanguage)
        }
        if phrase.final, !captions.isEmpty {
            lastSpeechEnd = max(lastSpeechEnd, phrase.start + duration)
            if language == "auto" {
                let visualLength = captions.reduce(0) { $0 + CaptionFormatting.visualLength(CaptionFormatting.clean($1.original)) }
                stabilizer.confirmFinal(language: effectiveLanguage, visualLength: visualLength)
            }
        }
        return captions
    }

    private func detectStabilizedLanguage(for phrase: SpeechPhrase, duration: Double, threads: Int32) -> String {
        if !phrase.final, let dominant = stabilizer.dominant, duration < 2.0 {
            return dominant
        }
        let maxId = Int(whisper_lang_max_id())
        guard maxId >= 0 else { return stabilizer.dominant ?? "auto" }
        let melStatus = phrase.samples.withUnsafeBufferPointer { samples in
            whisper_pcm_to_mel(context, samples.baseAddress, Int32(samples.count), threads)
        }
        guard melStatus == 0 else { return stabilizer.dominant ?? "auto" }

        var probs = [Float](repeating: 0, count: maxId + 1)
        let topId = probs.withUnsafeMutableBufferPointer { buffer in
            whisper_lang_auto_detect(context, 0, threads, buffer.baseAddress)
        }
        guard topId >= 0, Int(topId) < probs.count,
              let topPtr = whisper_lang_str(topId) else {
            return stabilizer.dominant ?? "auto"
        }
        let topLanguage = String(cString: topPtr)
        let topProbability = probs[Int(topId)]
        let dominantProbability = probability(for: stabilizer.dominant, in: probs)
        let preferredProbability = probability(for: stabilizer.preferredHint, in: probs)
        return stabilizer.resolveWhisper(
            topLanguage: topLanguage,
            topProbability: topProbability,
            dominantProbability: dominantProbability,
            preferredProbability: preferredProbability,
            duration: duration,
            final: phrase.final
        )
    }

    private func probability(for language: String?, in probs: [Float]) -> Float {
        guard let language else { return 0 }
        let id = language.withCString { whisper_lang_id($0) }
        guard id >= 0, Int(id) < probs.count else { return 0 }
        return probs[Int(id)]
    }

    static func clampedSegmentRange(t0: Int64, t1: Int64, duration: Double) -> (start: Double, end: Double) {
        let clampedDuration = duration.isFinite ? max(0, duration) : 0
        let start = max(0, min(clampedDuration, Double(t0) / 100))
        let end = max(start, min(clampedDuration, Double(t1) / 100))
        return (start, end)
    }
}
