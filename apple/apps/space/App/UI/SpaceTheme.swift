import SwiftUI

enum Ink {
    static let canvas = Color(red: 0.043, green: 0.039, blue: 0.035)
    static let raised = Color(red: 0.090, green: 0.082, blue: 0.074)
    static let lifted = Color(red: 0.137, green: 0.125, blue: 0.114)
    static let line = Color.white.opacity(0.09)

    static let paper = Color(red: 0.961, green: 0.941, blue: 0.910)
    static let dust = Color(red: 0.655, green: 0.624, blue: 0.584)
    static let faint = Color(red: 0.400, green: 0.380, blue: 0.353)

    static let accent = paper
    static let onAccent = canvas

    static let ember = Color(red: 1.0, green: 0.357, blue: 0.227)
    static let violet = Color(red: 0.635, green: 0.580, blue: 1.0)
    static let leaf = Color(red: 0.290, green: 0.855, blue: 0.502)

    static let pitch = Color.black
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

enum IconSize: CGFloat {
    case small = 13
    case medium = 17
    case large = 22
    case hero = 30
    case display = 44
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

    static func spaceIcon(_ size: IconSize, weight: Font.Weight = .semibold) -> Font {
        .system(size: size.rawValue, weight: weight)
    }
}

extension Animation {
    static let settle = Animation.spring(duration: 0.34, bounce: 0)
    static let lively = Animation.spring(duration: 0.42, bounce: 0.24)
    static let pop = Animation.spring(duration: 0.24, bounce: 0.42)
    static let lift = Animation.spring(duration: 0.45, bounce: 0.16)
    static let toss = Animation.spring(duration: 0.36, bounce: 0.08)
    static let quick = Animation.easeOut(duration: 0.14)
    static let fade = Animation.easeInOut(duration: 0.24)
}

enum SpaceMetrics {
    static let margin = Gap.xl
    static let barClearance: CGFloat = 96
}

enum Audience: Hashable {
    case friends
    case onlyYou

    var tint: Color { self == .friends ? Ink.accent : Ink.violet }
    var onTint: Color { self == .friends ? Ink.onAccent : Ink.canvas }
    var symbol: String { self == .friends ? "person.2.fill" : "lock.fill" }
}

extension SpacePerson {
    var initial: String { (name.hasPrefix("@") ? username : name).prefix(1).uppercased() }
}

extension SpaceModel {
    func friend(_ id: String) -> SpacePerson? { friends.first { $0.id == id } }
    func isMine(_ post: SpacePost) -> Bool { post.author.id == me.id }

    func isNamesake(_ person: SpacePerson) -> Bool {
        ([me] + friends).contains { $0.id != person.id && $0.name == person.name }
    }

    func plainName(_ person: SpacePerson) -> String {
        isNamesake(person) ? "\(person.name) @\(person.username)" : person.name
    }

    func spokenName(_ person: SpacePerson) -> String {
        isNamesake(person) ? "\(person.name), \(person.username)" : person.name
    }
}
