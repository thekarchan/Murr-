import Foundation
import SQLite3
import SwiftUI
import Testing

@main
struct Runner {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--benchmark"] {
            benchmarkArchiveGrouping()
            benchmarkCaptionFormatting()
            benchmarkCaptionReveal()
            benchmarkPhraseAccumulatorLead()
            try await benchmarkCheckpointing()
        } else if arguments.count == 3, arguments[0] == "--checkpoint-child", let seed = Int(arguments[2]) {
            try await writeInterruptedCheckpoint(at: URL(fileURLWithPath: arguments[1]), seed: seed)
            exit(EXIT_FAILURE)
        } else {
            exit(await Testing.__swiftPMEntryPoint())
        }
    }

    private static func benchmarkArchiveGrouping() {
        print("\n=== Archive Grouping ===")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for (count, days) in [(500, 30), (5_000, 365), (10_000, 1_000)] {
            let sessions = (0..<count).map { index in
                ArchiveEntry(title: "Archive \(index)", source: "System Audio",
                             started: Date(timeIntervalSince1970: Double(index % days) * 86_400 + Double(index)))
            }
            let before = {
                let dates = Set(sessions.map { calendar.startOfDay(for: $0.started) }).sorted(by: >)
                return dates.map { day in
                    ArchiveDay(date: day, sessions: sessions.filter { calendar.isDate($0.started, inSameDayAs: day) })
                }
            }
            let after = { ArchiveDay.group(sessions, calendar: calendar) }
            let reference = before()
            let grouped = after()
            precondition(reference.map(\.date) == grouped.map(\.date) && reference.map(\.sessions) == grouped.map(\.sessions))
            let (old, new) = compareMedian(before: { _ = before() }, after: { _ = after() })
            print(String(format: "%d sessions over %d days: %.3f ms → %.3f ms (%.1f×)", count, days, old, new, old / new))
        }
    }

    private static func benchmarkCaptionFormatting() {
        print("\n=== CaptionFormatting.clean (2,000 captions) ===")
        let samples = (0..<2_000).map { i in
            "<|zh|> [MUSIC] Hello, don't forget 12:30 & 3.14% 測試字幕 #\(i) ♪♪ ..."
        }
        let oldClean: (String) -> String = { raw in
            let stripped = raw.replacingOccurrences(of: #"<\|[^>]*\|>|\[[^\]]*\]|[♪🎵🎶]+"#, with: " ", options: .regularExpression)
            let chars = Array(stripped)
            var out = String()
            out.reserveCapacity(chars.count)
            for idx in chars.indices {
                let ch = chars[idx]
                if ch.isLetter || ch.isNumber || ch.isCurrencySymbol || ch == "%"
                    || ch.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) {
                    out.append(ch)
                } else if ch.isWhitespace {
                    out.append(" ")
                } else {
                    let prev = idx > 0 ? chars[idx - 1] : nil
                    let next = idx + 1 < chars.count ? chars[idx + 1] : nil
                    if (ch == "." || ch == ":"), let prev, let next, prev.isNumber, next.isNumber { out.append(ch) }
                    else if (ch == "'" || ch == "’" || ch == "-"), let prev, let next,
                            (prev.isLetter || prev.isNumber), (next.isLetter || next.isNumber) { out.append(ch) }
                    else { out.append(" ") }
                }
            }
            return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let (old, new) = compareMedian(
            before: { var n = 0; for s in samples { n += oldClean(s).utf8.count }; precondition(n > 0) },
            after: { var n = 0; for s in samples { n += CaptionFormatting.clean(s).utf8.count }; precondition(n > 0) }
        )
        print(String(format: "2,000 captions: %.3f ms → %.3f ms (%.1f×)", old, new, old / new))
    }

    private static func benchmarkCaptionReveal() {
        print("\n=== CaptionReveal.layers (120 frames, 60-word caption) ===")
        let words = (0..<60).map { "word\($0)" }
        let base = words.prefix(58).joined(separator: " ")
        let updated = words.joined(separator: " ")
        let initial = CaptionReveal(text: base, previous: [], startTime: 0)
        let reveal = CaptionReveal(text: updated, previous: initial.tokens, startTime: 100)
        let oldLayers: (TimeInterval) -> (AttributedString, AttributedString?) = { now in
            var sharp = AttributedString()
            var soft = AttributedString()
            var showsBlur = false
            for token in reveal.tokens {
                let (sa, ba) = token.layerOpacities(at: now)
                var seg = AttributedString(token.text)
                seg.foregroundColor = Color.white.opacity(sa)
                sharp.append(seg)
                seg.foregroundColor = Color.white.opacity(ba)
                soft.append(seg)
                showsBlur = showsBlur || ba > 0
            }
            return (sharp, showsBlur ? soft : nil)
        }
        let (oldAnim, newAnim) = compareMedian(
            before: {
                for f in 0..<120 { _ = oldLayers(100 + Double(f) * 0.002) }
            },
            after: {
                for f in 0..<120 { _ = reveal.layers(at: 100 + Double(f) * 0.002, color: .white, opacity: 1) }
            }
        )
        print(String(format: "120 animating frames: %.3f ms → %.3f ms (%.1f×)", oldAnim, newAnim, oldAnim / newAnim))

        let (oldSettled, newSettled) = compareMedian(
            before: {
                for _ in 0..<120 { _ = oldLayers(102) }
            },
            after: {
                for _ in 0..<120 { _ = reveal.layers(at: 102, color: .white, opacity: 1) }
            }
        )
        print(String(format: "120 settled frames:   %.3f ms → %.3f ms (%.1f×)", oldSettled, newSettled, oldSettled / newSettled))
    }

    private static func benchmarkPhraseAccumulatorLead() {
        print("\n=== PhraseAccumulator idle lead ring (10,000 silent frames) ===")
        let chunk = [Float](repeating: 0, count: 512)
        let frame = SpeechFrame(frame: AudioFrame(track: .system, time: 0, samples: chunk), voiced: false)
        let (old, new) = compareMedian(
            before: {
                var lead: [Float] = []
                for _ in 0..<10_000 {
                    lead.append(contentsOf: chunk)
                    if lead.count > 2_400 { lead.removeFirst(lead.count - 2_400) }
                }
                precondition(lead.count == 2_400)
            },
            after: {
                var acc = PhraseAccumulator()
                for _ in 0..<10_000 { _ = acc.add(frame, interim: true) }
            }
        )
        print(String(format: "10,000 silent frames: %.3f ms → %.3f ms (%.1f×)", old, new, old / new))
    }

    private static func benchmarkCheckpointing() async throws {
        print("\n=== ArchiveStore live checkpoints (100 sequential writes) ===")
        let oldURL = try temporaryArchive()
        let newURL = try temporaryArchive()
        defer {
            try? FileManager.default.removeItem(at: oldURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: newURL.deletingLastPathComponent())
        }
        let session = ArchiveEntry(title: "Bench", source: "System Audio", started: Date(timeIntervalSince1970: 0))

        // Old baseline: PRAGMA synchronous=FULL + re-prepare per statement.
        var db: OpaquePointer?
        precondition(sqlite3_open_v2(oldURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
            CREATE TABLE caption_checkpoints (
                id TEXT NOT NULL, session TEXT PRIMARY KEY,
                title TEXT NOT NULL, source TEXT NOT NULL, started REAL NOT NULL,
                start REAL NOT NULL, end REAL NOT NULL, original TEXT NOT NULL, language TEXT NOT NULL
            );
            """, nil, nil, nil) == SQLITE_OK)

        let clock = ContinuousClock()
        let oldStart = clock.now
        for i in 0..<100 {
            var stmt: OpaquePointer?
            let sql = """
                INSERT INTO caption_checkpoints (id, session, title, source, started, start, end, original, language)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(session) DO UPDATE SET id = excluded.id, start = excluded.start,
                    end = excluded.end, original = excluded.original, language = excluded.language
                """
            precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
            let d = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, UUID().uuidString, -1, d)
            sqlite3_bind_text(stmt, 2, session.id.uuidString, -1, d)
            sqlite3_bind_text(stmt, 3, session.title, -1, d)
            sqlite3_bind_text(stmt, 4, session.source, -1, d)
            sqlite3_bind_double(stmt, 5, 0)
            sqlite3_bind_double(stmt, 6, Double(i))
            sqlite3_bind_double(stmt, 7, Double(i + 1))
            sqlite3_bind_text(stmt, 8, "Draft caption \(i)", -1, d)
            sqlite3_bind_text(stmt, 9, "en", -1, d)
            precondition(sqlite3_step(stmt) == SQLITE_DONE)
            sqlite3_finalize(stmt)
        }
        let oldMs = ms(from: oldStart.duration(to: clock.now))

        let store = ArchiveStore(url: newURL)
        // Warm up DB init outside the write loop
        try await store.checkpoint(Caption(start: 0, end: 1, original: "warmup", sourceLanguage: "en"), in: session)
        let newStart = clock.now
        for i in 0..<100 {
            try await store.checkpoint(Caption(start: Double(i), end: Double(i + 1), original: "Draft caption \(i)", sourceLanguage: "en"), in: session)
        }
        let newMs = ms(from: newStart.duration(to: clock.now))
        print(String(format: "100 checkpoints: %.3f ms → %.3f ms (%.1f×)", oldMs, newMs, oldMs / newMs))
    }

    private static func compareMedian(before: () -> Void, after: () -> Void) -> (Double, Double) {
        var b: [Double] = []
        var a: [Double] = []
        for _ in 0..<5 {
            b.append(measure(before))
            a.append(measure(after))
        }
        return (b.sorted()[2], a.sorted()[2])
    }

    private static func measure(_ work: () -> Void) -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        work()
        return ms(from: start.duration(to: clock.now))
    }

    private static func ms(from duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1_000 + Double(c.attoseconds) / 1.0e15
    }
}
