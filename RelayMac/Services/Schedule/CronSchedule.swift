//
//  CronSchedule.swift
//  RelayMac
//
//  Cron expressions for local mode's scheduled tasks, as proxy tools write them:
//  five fields (minute hour day month weekday), or six with seconds first
//  (Quantumult X). Fields take `*`, `n`, `a-b`, `*/n`, `a-b/n` and lists; months
//  and weekdays also take names (JAN, MON); weekday 0 and 7 are Sunday. When both
//  day and weekday are restricted, either one matching is enough (Vixie cron).
//
//  Foundation only: Tools/ScriptRuntimeTests compiles it with swiftc.
//

import Foundation

struct CronSchedule: Equatable {
    let expression: String
    private let seconds: Set<Int>
    private let minutes: Set<Int>
    private let hours: Set<Int>
    private let days: Set<Int>
    private let months: Set<Int>
    /// 0 = Sunday … 6 = Saturday.
    private let weekdays: Set<Int>
    private let daysRestricted: Bool
    private let weekdaysRestricted: Bool

    init?(_ expression: String) {
        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 || fields.count == 6 else { return nil }
        let rest = fields.count == 6 ? Array(fields.dropFirst()) : fields
        let monthNames = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
        let dayNames = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
        guard let seconds = fields.count == 6 ? Self.parse(fields[0], 0...59) : [0],
              let minutes = Self.parse(rest[0], 0...59),
              let hours = Self.parse(rest[1], 0...23),
              let days = Self.parse(rest[2], 1...31),
              let months = Self.parse(rest[3], 1...12, names: monthNames, firstName: 1),
              let weekdays = Self.parse(rest[4], 0...7, names: dayNames, firstName: 0) else { return nil }
        self.expression = fields.joined(separator: " ")
        self.seconds = seconds
        self.minutes = minutes
        self.hours = hours
        self.days = days
        self.months = months
        self.weekdays = Set(weekdays.map { $0 % 7 })
        daysRestricted = !(rest[2] == "*" || rest[2] == "?")
        weekdaysRestricted = !(rest[4] == "*" || rest[4] == "?")
    }

    /// The values a field allows.
    private static func parse(_ field: String, _ range: ClosedRange<Int>, names: [String] = [], firstName: Int = 0) -> Set<Int>? {
        var values = Set<Int>()
        for part in field.uppercased().split(separator: ",") {
            let pieces = part.split(separator: "/", maxSplits: 1)
            var step = 1
            if pieces.count == 2 {
                guard let value = Int(pieces[1]), value > 0 else { return nil }
                step = value
            }
            func value(_ text: Substring) -> Int? {
                if let number = Int(text) { return number }
                return names.firstIndex(of: String(text)).map { $0 + firstName }
            }
            let base = pieces[0]
            var lower = range.lowerBound
            var upper = range.upperBound
            if base == "*" || base == "?" {
                // the whole range
            } else if let dash = base.firstIndex(of: "-") {
                guard let a = value(base[..<dash]), let b = value(base[base.index(after: dash)...]) else { return nil }
                lower = a
                upper = b
            } else {
                guard let a = value(base) else { return nil }
                lower = a
                // "5/15" means from 5 every 15.
                upper = pieces.count == 2 ? range.upperBound : a
            }
            guard range.contains(lower), range.contains(upper), lower <= upper else { return nil }
            values.formUnion(stride(from: lower, through: upper, by: step))
        }
        return values.isEmpty ? nil : values
    }

    private func dayMatches(_ day: Int, weekday: Int) -> Bool {
        switch (daysRestricted, weekdaysRestricted) {
        case (true, true): return days.contains(day) || weekdays.contains(weekday)
        case (true, false): return days.contains(day)
        case (false, true): return weekdays.contains(weekday)
        case (false, false): return true
        }
    }

    /// The first time after `date` (strictly) the schedule fires; nil if none within five years.
    func next(after date: Date, calendar: Calendar = .current) -> Date? {
        var calendar = calendar
        calendar.locale = Locale(identifier: "en_US_POSIX")
        guard var time = calendar.date(bySetting: .nanosecond, value: 0, of: date.addingTimeInterval(1)) else { return nil }
        if time <= date { time = time.addingTimeInterval(1) }
        let limit = date.addingTimeInterval(5 * 366 * 86_400)
        while time < limit {
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: time)
            guard let month = parts.month, let day = parts.day, let hour = parts.hour, let minute = parts.minute,
                  let second = parts.second, let weekday = parts.weekday else { return nil }
            if !months.contains(month) {
                guard let start = calendar.date(from: DateComponents(year: parts.year, month: month, day: 1)),
                      let next = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
                time = next
            } else if !dayMatches(day, weekday: weekday - 1) {
                guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: time)) else { return nil }
                time = next
            } else if !hours.contains(hour) {
                guard let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: time),
                      let next = calendar.date(byAdding: .hour, value: 1, to: start) else { return nil }
                time = next
            } else if !minutes.contains(minute) {
                guard let next = calendar.date(byAdding: .second, value: 60 - second, to: time) else { return nil }
                time = next
            } else if !seconds.contains(second) {
                time = time.addingTimeInterval(1)
            } else {
                return time
            }
        }
        return nil
    }

    /// The last time in `(start, end]` the schedule fired, if it did.
    func last(after start: Date, upTo end: Date, calendar: Calendar = .current) -> Date? {
        var found: Date?
        var cursor = start
        // Bounded: a schedule every second over a long sleep shouldn't spin.
        for _ in 0..<100_000 {
            guard let next = next(after: cursor, calendar: calendar), next <= end else { break }
            found = next
            cursor = next
        }
        return found
    }

    // MARK: Words

    /// "每天 08:00", "每 2 小时", "工作日 09:30"…, or the expression itself.
    var summary: String {
        let fields = expression.split(separator: " ").map(String.init)
        let rest = fields.count == 6 ? Array(fields.dropFirst()) : fields
        guard fields.count == 5 || fields[0] == "0" else { return expression }
        let (minute, hour, day, month, weekday) = (rest[0], rest[1], rest[2], rest[3], rest[4])
        guard month == "*" else { return expression }

        if minute.hasPrefix("*/"), hour == "*", day == "*", weekday == "*", let n = Int(minute.dropFirst(2)) {
            return "每 \(n) 分钟"
        }
        guard let m = Int(minute) else { return expression }
        if hour == "*", day == "*", weekday == "*" { return "每小时第 \(m) 分" }
        if hour.hasPrefix("*/"), day == "*", weekday == "*", let n = Int(hour.dropFirst(2)) {
            return m == 0 ? "每 \(n) 小时" : "每 \(n) 小时（第 \(m) 分）"
        }
        let hourList = hour.split(separator: ",").compactMap { Int($0) }
        guard !hourList.isEmpty, hourList.count == hour.split(separator: ",").count else { return expression }
        let times = hourList.map { String(format: "%02d:%02d", $0, m) }.joined(separator: "、")
        if day == "*", weekday == "*" { return "每天 \(times)" }
        if day == "*" {
            if weekday == "1-5" { return "工作日 \(times)" }
            if weekday == "0,6" || weekday == "6,0" { return "周末 \(times)" }
            let names = ["日", "一", "二", "三", "四", "五", "六", "日"]
            let list = weekday.split(separator: ",").compactMap { Int($0) }
            guard !list.isEmpty, list.count == weekday.split(separator: ",").count, list.allSatisfy({ (0...7).contains($0) }) else { return expression }
            return "每周" + list.map { names[$0] }.joined(separator: "、") + " \(times)"
        }
        if weekday == "*", let d = Int(day) { return "每月 \(d) 日 \(times)" }
        return expression
    }
}
