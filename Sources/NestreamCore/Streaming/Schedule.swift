import Foundation

/// One archive period. Each slot becomes a separate YouTube broadcast.
public struct ArchiveSlot: Equatable, Sendable {
    public let start: Date
    public let end: Date

    /// Stable identifier persisted with the broadcast, e.g. `2026-08-12T10:00:00+09:00`.
    public let key: String

    public init(start: Date, end: Date, key: String) {
        self.start = start
        self.end = end
        self.key = key
    }

    public func progress(at date: Date) -> Double {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        return min(max(date.timeIntervalSince(start) / total, 0), 1)
    }
}

/// Splits the day into archive slots at fixed local hours (02:00, 10:00, 18:00 by default).
public struct RotationSchedule: Sendable {
    public static let defaultHours = [2, 10, 18]

    public let hours: [Int]
    public let timeZone: TimeZone

    public init(hours: [Int] = RotationSchedule.defaultHours, timeZone: TimeZone) {
        precondition(!hours.isEmpty, "at least one rotation hour is required")
        self.hours = hours.sorted()
        self.timeZone = timeZone
    }

    public func slot(containing date: Date) -> ArchiveSlot {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: date)

        // 前日・当日・翌日の切替時刻を並べ、date を挟む 2 点を取る。
        let boundaries = (-1...1).flatMap { offset -> [Date] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { return [] }
            return hours.compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: day) }
        }
        let index = boundaries.lastIndex { $0 <= date } ?? 0
        let start = boundaries[index]
        let end = boundaries[min(index + 1, boundaries.count - 1)]
        return ArchiveSlot(start: start, end: end, key: Self.key(for: start, timeZone: timeZone))
    }

    public var hoursLabel: String {
        hours.map { String(format: "%d:00", $0) }.joined(separator: " / ")
    }

    private static func key(for date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
        return formatter.string(from: date)
    }
}
