import Foundation
import whisper

final class WhisperDecoder: PhraseDecoder {
    private let context: OpaquePointer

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

    func decode(_ phrase: SpeechPhrase, language: String) throws -> [Caption] {
        guard !phrase.samples.isEmpty else { return [] }
        var options = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        options.n_threads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
        options.print_special = false
        options.print_progress = false
        options.print_realtime = false
        options.print_timestamps = false
        options.no_context = true
        options.suppress_blank = true
        options.suppress_nst = true
        options.greedy.best_of = 1
        options.temperature_inc = 0
        let requested = language == "auto" ? "auto" : LanguageChoice.base(language)
        let status = requested.withCString { code in
            options.language = code
            return phrase.samples.withUnsafeBufferPointer {
                whisper_full(context, options, $0.baseAddress, Int32($0.count))
            }
        }
        guard status == 0 else { throw MurrError("Local Whisper recognition failed (\(status)).") }
        let duration = Double(phrase.samples.count) / Double(AudioFrame.rate)
        let detected = whisper_lang_str(whisper_full_lang_id(context)).map { String(cString: $0) } ?? "und"
        return (0..<whisper_full_n_segments(context)).compactMap { index in
            guard let value = whisper_full_get_segment_text(context, index) else { return nil }
            let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let (start, end) = Self.clampedSegmentRange(
                t0: whisper_full_get_segment_t0(context, index),
                t1: whisper_full_get_segment_t1(context, index),
                duration: duration
            )
            guard end > start else { return nil }
            return Caption(start: phrase.start + start, end: phrase.start + end, original: text,
                           sourceLanguage: language == "auto" ? detected : language)
        }
    }

    static func clampedSegmentRange(t0: Int64, t1: Int64, duration: Double) -> (start: Double, end: Double) {
        let clampedDuration = duration.isFinite ? max(0, duration) : 0
        let start = max(0, min(clampedDuration, Double(t0) / 100))
        let end = max(start, min(clampedDuration, Double(t1) / 100))
        return (start, end)
    }
}
