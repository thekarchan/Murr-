import Foundation

final class SenseVoiceDecoder: PhraseDecoder {
    static let languages: Set<String> = ["zh", "en", "yue", "ja", "ko"]
    private let libraryPath: String
    private let modelPath: String
    private let tokensPath: String
    private let context: OpaquePointer
    private var lockedFallback: (language: String, context: OpaquePointer)?
    private var stabilizer: LanguageStabilizer
    private var lastSpeechEnd: Double = -.infinity

    init(language: String) throws {
        guard let library = Bundle.main.privateFrameworksURL?.appending(path: "libsherpa-onnx-c-api.dylib") else {
            throw MurrError("The SenseVoice engine is missing from this installation of Murr.")
        }
        let code = LanguageChoice.base(language)
        let model = ModelAssets.url(for: .senseVoice)
        let tokens = model.deletingLastPathComponent().appending(path: "tokens.txt")
        guard let context = MRVoiceCreate(library.path, model.path, tokens.path, code) else {
            throw MurrError("SenseVoice could not load its local model. Try reinstalling it in Models.")
        }
        self.libraryPath = library.path
        self.modelPath = model.path
        self.tokensPath = tokens.path
        self.context = context
        self.stabilizer = LanguageStabilizer(
            preferredHint: LanguageStabilizer.systemPreferredLanguage(supported: Self.languages)
        )
    }

    deinit {
        if let lockedFallback { MRVoiceDestroy(lockedFallback.context) }
        MRVoiceDestroy(context)
    }

    func resetLanguageContext() {
        stabilizer.reset()
        lastSpeechEnd = -.infinity
    }

    func decode(_ phrase: SpeechPhrase, language: String) throws -> [Caption] {
        let duration = Double(phrase.samples.count) / Double(AudioFrame.rate)
        if language == "auto", !phrase.final,
           let dominant = stabilizer.dominant,
           let fallback = lockedFallback, fallback.language == dominant {
            guard let decoded = try runDecode(phrase, on: fallback.context) else { return [] }
            return makeCaption(decoded, phrase: phrase, duration: duration, language: dominant)
        }

        guard let decoded = try runDecode(phrase, on: context) else { return [] }
        if language != "auto" {
            return makeCaption(decoded, phrase: phrase, duration: duration, language: language)
        }

        let detected = Self.languages.contains(decoded.language) ? decoded.language : "und"
        let cleaned = CaptionFormatting.clean(decoded.text)
        switch stabilizer.evaluateSenseVoice(detected: detected, text: cleaned, duration: duration, final: phrase.final) {
        case .accept(let resolved):
            return makeCaption(decoded, phrase: phrase, duration: duration, language: resolved)
        case .redecode(let target):
            guard Self.languages.contains(target), let fallbackContext = fallbackRecognizer(for: target) else {
                return makeCaption(decoded, phrase: phrase, duration: duration, language: detected)
            }
            guard let rescued = try runDecode(phrase, on: fallbackContext) else { return [] }
            if phrase.final {
                stabilizer.confirmFinal(language: target, visualLength: CaptionFormatting.visualLength(CaptionFormatting.clean(rescued.text)))
            }
            return makeCaption(rescued, phrase: phrase, duration: duration, language: target)
        }
    }

    private struct RawDecoded {
        let text: String
        let language: String
        let firstWord: Float
    }

    private func runDecode(_ phrase: SpeechPhrase, on decoderContext: OpaquePointer) throws -> RawDecoded? {
        let value = phrase.samples.withUnsafeBufferPointer { samples -> MRVoiceResult? in
            guard let base = samples.baseAddress else { return nil }
            return MRVoiceDecode(decoderContext, base, Int32(samples.count))
        }
        guard let value else { return nil }
        defer { MRVoiceFreeResult(value) }
        guard let text = value.text else { throw MurrError("SenseVoice could not decode this audio segment.") }
        let original = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard original.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return nil }
        let event = value.event.map { String(cString: $0) }
        let duration = Double(phrase.samples.count) / Double(AudioFrame.rate)
        let inConversation = (phrase.start - lastSpeechEnd) <= 8.0
        if SpeechNoiseFilter.isLikelyHallucination(
            text: original,
            duration: duration,
            isNonSpeechEvent: LanguageStabilizer.isNonSpeechEvent(event),
            inActiveConversation: inConversation
        ) {
            return nil
        }
        let code = value.language.map { String(cString: $0).trimmingCharacters(in: CharacterSet(charactersIn: "<>|")) } ?? "und"
        return RawDecoded(text: original, language: code, firstWord: value.firstWord)
    }

    private func makeCaption(_ decoded: RawDecoded, phrase: SpeechPhrase, duration: Double, language: String) -> [Caption] {
        let locale = Locale.Language(identifier: language)
        let usesTraditional = LanguageChoice.base(language) == "yue" || locale.script?.identifier == "Hant"
        let displayed = usesTraditional
            ? decoded.text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? decoded.text
            : decoded.text
        let offset = decoded.firstWord.isFinite ? min(duration * 0.9, max(Double(decoded.firstWord), 0)) : 0
        if phrase.final {
            lastSpeechEnd = max(lastSpeechEnd, phrase.start + duration)
        }
        return [Caption(start: phrase.start + offset, end: phrase.start + duration, original: displayed, sourceLanguage: language)]
    }

    private func fallbackRecognizer(for language: String) -> OpaquePointer? {
        if let lockedFallback {
            if lockedFallback.language == language { return lockedFallback.context }
            MRVoiceDestroy(lockedFallback.context)
            self.lockedFallback = nil
        }
        guard let created = MRVoiceCreate(libraryPath, modelPath, tokensPath, language) else { return nil }
        lockedFallback = (language, created)
        return created
    }
}
