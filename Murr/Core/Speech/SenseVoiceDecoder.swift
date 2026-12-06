import Foundation

final class SenseVoiceDecoder: PhraseDecoder {
    static let languages: Set<String> = ["zh", "en", "yue", "ja", "ko"]
    private let context: OpaquePointer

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
        self.context = context
    }

    deinit { MRVoiceDestroy(context) }

    func decode(_ phrase: SpeechPhrase, language: String) throws -> [Caption] {
        let value = phrase.samples.withUnsafeBufferPointer { samples -> MRVoiceResult? in
            guard let base = samples.baseAddress else { return nil }
            return MRVoiceDecode(context, base, Int32(samples.count))
        }
        guard let value else { return [] }
        defer { MRVoiceFreeResult(value) }
        guard let text = value.text else { throw MurrError("SenseVoice could not decode this audio segment.") }
        let original = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard original.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return [] }
        let code = value.language.map { String(cString: $0).trimmingCharacters(in: CharacterSet(charactersIn: "<>|")) } ?? "und"
        let detected = language == "auto" ? (Self.languages.contains(code) ? code : "und") : language
        let locale = Locale.Language(identifier: detected)
        let usesTraditional = LanguageChoice.base(detected) == "yue" || locale.script?.identifier == "Hant"
        let displayed = usesTraditional
            ? original.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? original
            : original
        let duration = Double(phrase.samples.count) / Double(AudioFrame.rate)
        let offset = value.firstWord.isFinite ? min(duration * 0.9, max(Double(value.firstWord), 0)) : 0
        return [Caption(start: phrase.start + offset, end: phrase.start + duration, original: displayed, sourceLanguage: detected)]
    }
}
