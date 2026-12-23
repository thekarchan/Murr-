import Foundation

enum TranscriptFile {
    static func encode(_ transcript: ArchivedTranscript, format: ExportFormat) throws -> Data {
        let captions = transcript.captions
        let text: String
        switch format {
        case .json:
            let sanitized = ArchivedTranscript(
                session: transcript.session,
                captions: captions.map { caption in
                    var copy = caption
                    copy.start = copy.start.isFinite ? max(0, copy.start) : 0
                    copy.end = copy.end.isFinite ? max(copy.start, copy.end) : copy.start
                    return copy
                }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return try encoder.encode(sanitized)
        case .txt:
            text = captions.map { "\(timestampHeader($0))\n\(captionText($0))" }.joined(separator: "\n\n")
        case .md:
            text = "# \(transcript.session.title)\n\n" + captions.map {
                "**\(timestampHeader($0))**\n\n\(captionText($0))"
            }.joined(separator: "\n\n")
        case .srt:
            text = captions.isEmpty ? "" : captions.enumerated().map { index, caption in
                let end = max(caption.start, caption.end)
                return "\(index + 1)\n\(timestamp(caption.start, separator: ",")) --> \(timestamp(end, separator: ","))\n\(cueText(caption))"
            }.joined(separator: "\n\n") + "\n"
        case .vtt:
            let body = captions.map {
                let end = max($0.start, $0.end)
                return "\(timestamp($0.start)) --> \(timestamp(end))\n\(cueText($0))"
            }.joined(separator: "\n\n")
            text = body.isEmpty ? "WEBVTT\n" : "WEBVTT\n\n\(body)\n"
        }
        return Data(text.utf8)
    }

    static func timestamp(_ time: Double, separator: String = ".") -> String {
        let total = Int((max(0, time.isFinite ? min(time, 315_576_000) : 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", total / 3_600_000, total / 60_000 % 60,
                      total / 1000 % 60, separator, total % 1000)
    }

    private static func timestampHeader(_ caption: Caption) -> String {
        if let speaker = caption.speaker, !speaker.isEmpty {
            return "\(timestamp(caption.start)) · \(speaker)"
        }
        return timestamp(caption.start)
    }

    private static func captionText(_ caption: Caption) -> String {
        [caption.original, caption.translation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func cueText(_ caption: Caption) -> String {
        let base = captionText(caption)
            .replacingOccurrences(of: "-->", with: "->")
            .split(whereSeparator: \.isNewline)
            .joined(separator: "\n")
        if let speaker = caption.speaker, !speaker.isEmpty {
            return "\(speaker): \(base)"
        }
        return base
    }
}
