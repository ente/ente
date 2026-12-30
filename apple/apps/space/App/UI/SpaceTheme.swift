import SwiftUI

enum Ink {
    static let canvas = Color(red: 0.043, green: 0.039, blue: 0.035)
    static let raised = Color(red: 0.090, green: 0.082, blue: 0.074)
    static let lifted = Color(red: 0.137, green: 0.125, blue: 0.114)
    static let line = Color.white.opacity(0.09)
    static let paper = Color(red: 0.961, green: 0.941, blue: 0.910)
    static let dust = Color(red: 0.655, green: 0.624, blue: 0.584)
    static let faint = Color(red: 0.400, green: 0.380, blue: 0.353)
    static let ember = Color(red: 1.0, green: 0.357, blue: 0.227)
    static let violet = Color(red: 0.635, green: 0.580, blue: 1.0)
    static let leaf = Color(red: 0.290, green: 0.855, blue: 0.502)
    static let onPhoto = Color.white
    static let scrim = Color.black.opacity(0.5)
    static let shade = Color.black.opacity(0.76)
    static let glass = Color.white.opacity(0.14)
}

extension Color {
    var wash: Color { opacity(0.14) }
    var edge: Color { opacity(0.3) }
}

enum Gap {
    static let hair: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 28
}

enum Corner {
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 20
    static let xl: CGFloat = 28
}

extension Font {
    static let spaceHero = Font.system(.largeTitle, design: .rounded, weight: .heavy)
    static let spaceTitle = Font.system(.title2, design: .rounded, weight: .bold)
    static let spaceName = Font.system(.headline, design: .rounded, weight: .semibold)
    static let spaceLabel = Font.system(.subheadline, design: .rounded, weight: .medium)
    static let spaceSmall = Font.system(.footnote, design: .rounded, weight: .medium)
    static let spaceTiny = Font.system(.caption2, design: .rounded, weight: .semibold)
    static let spaceProse = Font.system(.body, design: .serif)
    static let spaceProseLarge = Font.system(.title3, design: .serif)
    static let spaceLead = Font.system(.title, design: .serif)
    static let spaceWhisper = Font.system(.footnote, design: .serif).italic()
}

extension Animation {
    static let settle = Animation.spring(duration: 0.34, bounce: 0)
    static let lively = Animation.spring(duration: 0.42, bounce: 0.24)
    static let pop = Animation.spring(duration: 0.24, bounce: 0.42)
    static let fade = Animation.easeInOut(duration: 0.24)
}

enum SpaceMetrics {
    static let margin = Gap.xl
    static let barClearance: CGFloat = 96
}

enum Audience: Hashable {
    case friends
    case onlyYou

    var tint: Color { self == .friends ? Ink.paper : Ink.violet }
    var onTint: Color { Ink.canvas }
    var symbol: String { self == .friends ? "person.2.fill" : "lock.fill" }
}

extension SpaceModel {
    func friend(_ id: String) -> Person? { friends.first { $0.id == id }?.person }
    func isMine(_ post: Post) -> Bool { post.author.id == me.id }

    func isNamesake(_ person: Person) -> Bool {
        ([me] + friends.map(\.person)).contains {
            $0.id != person.id && $0.displayName == person.displayName
        }
    }

    func plainName(_ person: Person) -> String {
        isNamesake(person) ? "\(person.displayName) @\(person.username)" : person.displayName
    }

    func spokenName(_ person: Person) -> String {
        isNamesake(person) ? "\(person.displayName), \(person.username)" : person.displayName
    }
}
