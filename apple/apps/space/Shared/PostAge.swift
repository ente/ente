import Foundation

extension Date {
    private func minutes(until now: Date) -> Int {
        Int(now.timeIntervalSince(self).rounded()) / 60
    }

    func postAge(at now: Date = .now) -> String {
        switch minutes(until: now) {
        case ..<1: Strings.ageNow
        case let minutes where minutes < 60: Strings.ageMinutes(minutes)
        case let minutes where minutes < 24 * 60: Strings.ageHours(minutes / 60)
        case let minutes where minutes < 7 * 24 * 60: Strings.ageDays(minutes / (24 * 60))
        default: formatted(.dateTime.day().month(.abbreviated))
        }
    }

    func spokenPostAge(at now: Date = .now) -> String {
        switch minutes(until: now) {
        case ..<1: Strings.justNow
        case let minutes where minutes < 60: Strings.minutesAgo(minutes)
        case let minutes where minutes < 24 * 60: Strings.hoursAgo(minutes / 60)
        case let minutes where minutes < 7 * 24 * 60: Strings.daysAgo(minutes / (24 * 60))
        default: postAge(at: now)
        }
    }

    func postAgeChanges(from start: Date, to end: Date) -> [Date] {
        let minutes = Array(1..<60) + (1..<24).map { $0 * 60 } + (1...7).map { $0 * 24 * 60 }
        return minutes.map { self + Double($0) * 60 }.filter { $0 > start && $0 <= end }
    }
}
