import Foundation
import Testing

@main
struct Runner {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--benchmark"] {
            benchmarkArchiveGrouping()
        } else if arguments.count == 3, arguments[0] == "--checkpoint-child", let seed = Int(arguments[2]) {
            try await writeInterruptedCheckpoint(at: URL(fileURLWithPath: arguments[1]), seed: seed)
            exit(EXIT_FAILURE)
        } else {
            exit(await Testing.__swiftPMEntryPoint())
        }
    }

    private static func benchmarkArchiveGrouping() {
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

            var beforeSamples: [Double] = []
            var afterSamples: [Double] = []
            for _ in 0..<5 {
                beforeSamples.append(measure(before, count: count))
                afterSamples.append(measure(after, count: count))
            }
            let old = beforeSamples.sorted()[2]
            let new = afterSamples.sorted()[2]
            print(String(format: "%d sessions over %d days: %.3f ms → %.3f ms (%.1f×)", count, days, old, new, old / new))
        }
    }

    private static func measure(_ group: () -> [ArchiveDay], count: Int) -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        let result = group()
        let duration = start.duration(to: clock.now).components
        precondition(result.reduce(0) { $0 + $1.sessions.count } == count)
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1.0e15
    }
}
