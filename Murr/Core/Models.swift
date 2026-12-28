import Foundation

enum InputMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "System Audio", microphone = "Microphone"
    var id: Self { self }
    var usesSystem: Bool { self == .system }
    var usesMicrophone: Bool { self == .microphone }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "Application" || raw == "System Audio + Microphone" {
            self = .system
        } else if let mode = Self(rawValue: raw) {
            self = mode
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unknown InputMode: \(raw)")
            )
        }
    }
}

enum CaptionMode: String, Codable, CaseIterable, Identifiable {
    case original = "Original", translated = "Translation", bilingual = "Bilingual"
    var id: Self { self }
}

enum DisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case overlay = "Live Captions"
    case background = "Background Transcription"

    var id: Self { self }
    var hidesOverlay: Bool { self == .background }

    var summary: String {
        switch self {
        case .overlay:
            "Show live captions on the desktop while saving transcripts to Archives."
        case .background:
            "Hide desktop captions and mascot while transcribing audio in the background to Archives."
        }
    }
}

enum SpeechEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic = "Automatic", apple = "Apple Speech", senseVoice = "SenseVoice", whisper = "Whisper"
    var id: Self { self }
}

enum SpeechModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case senseVoice = "SenseVoiceSmall INT8 · 239.5 MB"
    case tiny = "Tiny · 32.2 MB"
    case turbo = "Large v3 Turbo · 574 MB"

    var id: Self { self }

    var title: String {
        switch self {
        case .senseVoice: "SenseVoiceSmall"
        case .tiny: "Whisper Tiny"
        case .turbo: "Whisper Large v3 Turbo"
        }
    }

    var sizeLabel: String {
        switch self {
        case .senseVoice: "239.5 MB"
        case .tiny: "32.2 MB"
        case .turbo: "574 MB"
        }
    }

    var displayLabel: String { "\(title) · \(sizeLabel)" }

    var languageSummary: String {
        switch self {
        case .senseVoice: "Chinese, Cantonese, English, Japanese, and Korean"
        case .tiny: "Multilingual (90+ languages) · Lightweight"
        case .turbo: "Multilingual (90+ languages, including Cantonese) · High accuracy"
        }
    }

    var directory: String {
        switch self {
        case .senseVoice: "sensevoice-small-int8"
        case .tiny: "whisper-tiny"
        case .turbo: "whisper-large-v3-turbo"
        }
    }

    var files: [ModelFile] {
        switch self {
        case .senseVoice:
            [
                ModelFile(name: "model.int8.onnx", bytes: 239_233_841,
                          sha256: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
                ModelFile(name: "tokens.txt", bytes: 315_894,
                          sha256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc")
            ]
        case .tiny:
            [ModelFile(name: "ggml-tiny-q5_1.bin", bytes: 32_152_673,
                       sha256: "818710568da3ca15689e31a743197b520007872ff9576237bda97bd1b469c3d7")]
        case .turbo:
            [ModelFile(name: "ggml-large-v3-turbo-q5_0.bin", bytes: 574_041_195,
                       sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")]
        }
    }

    var source: String {
        switch self {
        case .senseVoice:
            "csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/"
        case .tiny, .turbo:
            "ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/"
        }
    }
}

struct ModelFile: Sendable {
    let name: String
    let bytes: Int64
    let sha256: String
}

enum VoiceprintModel {
    static let title = "3D-Speaker CAM++"
    static let sizeLabel = "28.3 MB"
    static let directory = "speaker-campplus-zh-en"
    static let file = ModelFile(
        name: "3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx",
        bytes: 28_281_165,
        sha256: "53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b"
    )
    static let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx")!
}

enum SileroVadModel {
    static let title = "Silero VAD"
    static let sizeLabel = "0.6 MB"
    static let directory = "silero-vad"
    static let file = ModelFile(
        name: "silero_vad.onnx",
        bytes: 643_854,
        sha256: "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"
    )
    static let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx")!
}

struct LanguageChoice: Identifiable, Hashable, Sendable {
    let id: String
    var name: String {
        switch id {
        case "auto": "Detect Automatically"
        case "zh-CN": "中文（简体）"
        case "zh-TW": "國語（繁體）"
        case "yue-HK": "粵語"
        default: Locale.current.localizedString(forIdentifier: id) ?? id
        }
    }
    static let common = ["en-US", "zh-CN", "zh-TW", "yue-HK", "ja-JP", "ko-KR", "fr-FR",
                         "de-DE", "es-ES", "it-IT", "pt-BR", "ru-RU", "ar-SA",
                         "hi-IN", "nl-NL", "pl-PL", "tr-TR", "id-ID", "vi-VN", "th-TH"]
    static func base(_ id: String) -> String {
        Locale(identifier: id).language.languageCode?.identifier ?? id
    }
}

struct Caption: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var start: Double
    var end: Double
    var original: String
    var sourceLanguage: String
    var translation: String? = nil
    var targetLanguage: String? = nil
    var recoveredDraft: Bool? = nil
    var speaker: String? = nil
}

struct ArchiveEntry: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var source: String
    var started: Date
    var ended: Date? = nil
}

struct ArchiveDay: Identifiable {
    let date: Date
    let sessions: [ArchiveEntry]
    var id: Date { date }

    static func group(_ sessions: [ArchiveEntry], calendar: Calendar = .current) -> [Self] {
        Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.started) }
            .map { Self(date: $0.key, sessions: $0.value) }
            .sorted { $0.date > $1.date }
    }
}

struct ArchivedTranscript: Codable, Sendable {
    var session: ArchiveEntry
    var captions: [Caption]
}

enum ExportFormat: String, Codable, Identifiable, CaseIterable {
    case txt, md, srt, vtt, json
    var id: Self { self }
    var name: String {
        switch self {
        case .md: "Markdown"
        default: rawValue.uppercased()
        }
    }
}

struct CaptureSource: Equatable, Sendable {
    var mode: InputMode
    var deviceUID: String?

    func matchesActiveInput(_ other: CaptureSource) -> Bool {
        guard mode == other.mode else { return false }
        return mode.usesMicrophone ? deviceUID == other.deviceUID : true
    }

    var title: String { mode.rawValue }
}

enum MurrPaths {
    static let support = URL.applicationSupportDirectory.appending(path: "Murr", directoryHint: .isDirectory)
    static let archive = support.appending(path: "Captions.sqlite3")
    static let models = support.appending(path: "Models", directoryHint: .isDirectory)
    static let voiceprint = support.appending(path: "Voiceprint.json")
}

struct MurrError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum CaptionFormatting {
    static func clean(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var out = String()
        out.reserveCapacity(raw.utf8.count)
        var pendingSpace = false
        var prevChar: Character? = nil

        @inline(__always)
        func emitSpace() {
            if !out.isEmpty { pendingSpace = true }
            prevChar = nil
        }

        @inline(__always)
        func isPreservedWordChar(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch.isCurrencySymbol || ch == "%"
                || ch.unicodeScalars.allSatisfy({ $0.properties.isIdeographic })
        }

        var index = raw.startIndex
        let end = raw.endIndex
        while index < end {
            let ch = raw[index]
            let nextIndex = raw.index(after: index)

            // Skip <|...|> tags
            if ch == "<", nextIndex < end, raw[nextIndex] == "|" {
                var scan = raw.index(after: nextIndex)
                var closed: String.Index? = nil
                while scan < end {
                    if raw[scan] == ">" { break }
                    if raw[scan] == "|" {
                        let afterBar = raw.index(after: scan)
                        if afterBar < end, raw[afterBar] == ">" {
                            closed = raw.index(after: afterBar)
                            break
                        }
                    }
                    scan = raw.index(after: scan)
                }
                if let closed {
                    emitSpace()
                    index = closed
                    continue
                }
            }

            // Skip [...] tags
            if ch == "[" {
                var scan = nextIndex
                var closed: String.Index? = nil
                while scan < end {
                    if raw[scan] == "]" {
                        closed = raw.index(after: scan)
                        break
                    }
                    scan = raw.index(after: scan)
                }
                if let closed {
                    emitSpace()
                    index = closed
                    continue
                }
            }

            // Skip music symbols
            if ch == "♪" || ch == "🎵" || ch == "🎶" {
                emitSpace()
                index = nextIndex
                continue
            }

            if isPreservedWordChar(ch) {
                if pendingSpace { out.append(" "); pendingSpace = false }
                out.append(ch)
                prevChar = ch
                index = nextIndex
                continue
            }

            if ch.isWhitespace {
                emitSpace()
                index = nextIndex
                continue
            }

            let nextChar: Character? = nextIndex < end ? raw[nextIndex] : nil
            if (ch == "." || ch == ":"),
               let prev = prevChar, let next = nextChar,
               prev.isNumber, next.isNumber {
                if pendingSpace { out.append(" "); pendingSpace = false }
                out.append(ch)
                prevChar = ch
                index = nextIndex
                continue
            }
            if (ch == "'" || ch == "’" || ch == "-"),
               let prev = prevChar, let next = nextChar,
               (prev.isLetter || prev.isNumber),
               (next.isLetter || next.isNumber) {
                if pendingSpace { out.append(" "); pendingSpace = false }
                out.append(ch)
                prevChar = ch
                index = nextIndex
                continue
            }

            emitSpace()
            index = nextIndex
        }
        return out
    }

    static func isWideCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    static func visualLength(_ text: String) -> Int {
        var length = 0
        for ch in text {
            length += isWideCharacter(ch) ? 2 : 1
        }
        return length
    }

    static func canMerge(_ previous: String, with next: String) -> Bool {
        let prevLen = visualLength(previous)
        let nextLen = visualLength(next)
        guard prevLen > 0, nextLen > 0 else { return false }
        let combined = prevLen + 1 + nextLen
        guard combined <= 72 else { return false }
        return prevLen <= 28 || nextLen <= 14
    }
}
