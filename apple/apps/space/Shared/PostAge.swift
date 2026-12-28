import Foundation

extension Date {
    private func minutes(until now: Date) -> Int {
        Int(now.timeIntervalSince(self).rounded()) / 60
    }

    func postAge(at now: Date = .now) -> String {
        switch minutes(until: now) {
        case ..<1: String(localized: "now")
        case let minutes where minutes < 60: String(localized: "\(minutes)m")
        case let minutes where minutes < 24 * 60: String(localized: "\(minutes / 60)h")
        case let minutes where minutes < 7 * 24 * 60:
            String(localized: "\(minutes / (24 * 60))d")
        default: formatted(.dateTime.day().month(.abbreviated))
        }
    }

    func spokenPostAge(at now: Date = .now) -> String {
        switch minutes(until: now) {
        case ..<1: String(localized: "just now")
        case let minutes where minutes < 60: String(localized: "\(minutes) minutes ago")
        case let minutes where minutes < 24 * 60: String(localized: "\(minutes / 60) hours ago")
        case let minutes where minutes < 7 * 24 * 60:
            String(localized: "\(minutes / (24 * 60)) days ago")
        default: postAge(at: now)
        }
    }

    func postAgeChanges(from start: Date, to end: Date) -> [Date] {
        let minutes = Array(1..<60) + (1..<24).map { $0 * 60 } + (1...7).map { $0 * 24 * 60 }
        return minutes.map { self + Double($0) * 60 }.filter { $0 > start && $0 <= end }
    }
}
