import Foundation

enum TranscriptFile {
    static func encode(_ transcript: ArchivedTranscript, format: ExportFormat) throws -> Data {
        let captions = transcript.captions
        let text: String
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return try encoder.encode(transcript)
        case .txt:
            text = captions.map { "\(timestamp($0.start))\n\(captionText($0))" }.joined(separator: "\n\n")
        case .md:
            text = "# \(transcript.session.title)\n\n" + captions.map {
                "**\(timestamp($0.start))**\n\n\(captionText($0))"
            }.joined(separator: "\n\n")
        case .srt:
            text = captions.enumerated().map { index, caption in
                "\(index + 1)\n\(timestamp(caption.start, separator: ",")) --> \(timestamp(caption.end, separator: ","))\n\(captionText(caption))"
            }.joined(separator: "\n\n") + "\n"
        case .vtt:
            text = "WEBVTT\n\n" + captions.map {
                "\(timestamp($0.start)) --> \(timestamp($0.end))\n\(captionText($0))"
            }.joined(separator: "\n\n") + "\n"
        }
        return Data(text.utf8)
    }

    static func timestamp(_ time: Double, separator: String = ".") -> String {
        let total = Int((max(0, time.isFinite ? min(time, 315_576_000) : 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", total / 3_600_000, total / 60_000 % 60,
                      total / 1000 % 60, separator, total % 1000)
    }

    private static func captionText(_ caption: Caption) -> String {
        [caption.original, caption.translation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
