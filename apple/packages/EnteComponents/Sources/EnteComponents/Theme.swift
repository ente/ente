import EnteFonts
import SwiftUI

public enum EnteApp: Sendable {
    case photos
    case auth
    case locker
    case space
}

public enum ThemeMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

public struct Palette: Sendable {
    public let isDark: Bool
    public let primary: Color
    public let onPrimary: Color
    public let primarySurface: Color
    public let primaryDark: Color
    public let primaryDarker: Color
    public let text: Color
    public let mutedText: Color
    public let hintText: Color
    public let disabledText: Color
    public let reverseText: Color
    public let background: Color
    public let inverseBackground: Color
    public let surface: Color
    public let fill: Color
    public let fillDarker: Color
    public let fillDarkest: Color
    public let border: Color
    public let faintBorder: Color
    public let danger: Color
    public let dangerDarker: Color
    public let caution: Color
    public let information: Color

    fileprivate static func make(app: EnteApp, dark: Bool) -> Palette {
        switch app {
        case .photos: photos(dark: dark)
        case .auth:
            neutral(
                dark: dark, primary: 0x9610D6, primarySurface: dark ? 0x271C32 : 0xF4E7FC,
                primaryDark: 0x7A0CAE, primaryDarker: 0x5D0884)
        case .locker:
            neutral(
                dark: dark, primary: 0x1071FF, primarySurface: dark ? 0x292929 : 0xE7EFFA,
                primaryDark: 0x0E5FD9, primaryDarker: 0x0B4CAD)
        case .space: space
        }
    }

    private static func photos(dark: Bool) -> Palette {
        Palette(
            isDark: dark,
            primary: Color(hex: dark ? 0x34D058 : 0x0A842B),
            onPrimary: dark ? Color(hex: 0x04210D) : .white,
            primarySurface: Color(hex: dark ? 0x12301A : 0xDDEEDF),
            primaryDark: Color(hex: 0x0A842B),
            primaryDarker: Color(hex: 0x076A22),
            text: dark ? .white : .black,
            mutedText: Color(hex: dark ? 0x9E9EA6 : 0x6E6E73),
            hintText: Color(hex: 0x8E8E93),
            disabledText: Color(hex: dark ? 0x636366 : 0xAEAEB2),
            reverseText: dark ? .black : .white,
            background: Color(hex: dark ? 0x000000 : 0xF2F2F7),
            inverseBackground: Color(hex: dark ? 0xF4F4F4 : 0x161616),
            surface: Color(hex: dark ? 0x1C1C1E : 0xFFFFFF),
            fill: Color(hex: dark ? 0x1C1C1E : 0xE5E5EA),
            fillDarker: Color(hex: dark ? 0x2C2C2E : 0xD9D9DE),
            fillDarkest: Color(hex: dark ? 0x3A3A3C : 0xCFCFD4),
            border: Color(hex: dark ? 0x3A3A3C : 0xD1D1D6),
            faintBorder: Color(hex: dark ? 0x2C2C2E : 0xE5E5EA),
            danger: Color(hex: dark ? 0xFF6961 : 0xD70015),
            dangerDarker: Color(hex: 0xC52E2E),
            caution: Color(hex: 0xF08A1E),
            information: Color(hex: 0x1071FF)
        )
    }

    private static let space = Palette(
        isDark: true,
        primary: Color(hex: 0xF5F0E8),
        onPrimary: Color(hex: 0x0B0A09),
        primarySurface: Color(hex: 0x262321),
        primaryDark: Color(hex: 0xE4DED4),
        primaryDarker: Color(hex: 0xD2CBC0),
        text: Color(hex: 0xF5F0E8),
        mutedText: Color(hex: 0xA79F95),
        hintText: Color(hex: 0x8A837A),
        disabledText: Color(hex: 0x66615A),
        reverseText: Color(hex: 0x0B0A09),
        background: Color(hex: 0x0B0A09),
        inverseBackground: Color(hex: 0xF5F0E8),
        surface: Color(hex: 0x171513),
        fill: Color(hex: 0x262321),
        fillDarker: Color(hex: 0x302C29),
        fillDarkest: Color(hex: 0x3A3633),
        border: Color(hex: 0x3A3633),
        faintBorder: Color(hex: 0x262321),
        danger: Color(hex: 0xFF5B3A),
        dangerDarker: Color(hex: 0xD9482B),
        caution: Color(hex: 0xF2B84B),
        information: Color(hex: 0xA294FF)
    )

    private static func neutral(
        dark: Bool, primary: UInt, primarySurface: UInt, primaryDark: UInt, primaryDarker: UInt
    ) -> Palette {
        Palette(
            isDark: dark,
            primary: Color(hex: primary),
            onPrimary: .white,
            primarySurface: Color(hex: primarySurface),
            primaryDark: Color(hex: primaryDark),
            primaryDarker: Color(hex: primaryDarker),
            text: dark ? .white : .black,
            mutedText: Color(hex: dark ? 0x999999 : 0x666666),
            hintText: Color(hex: 0x969696),
            disabledText: Color(hex: dark ? 0x414141 : 0xD6D6D6),
            reverseText: dark ? .black : .white,
            background: Color(hex: dark ? 0x161616 : 0xF4F4F4),
            inverseBackground: Color(hex: dark ? 0xF4F4F4 : 0x161616),
            surface: Color(hex: dark ? 0x212121 : 0xFFFFFF),
            fill: Color(hex: dark ? 0x0A0A0A : 0xEAEAEA),
            fillDarker: Color(hex: dark ? 0x141414 : 0xDEDEDE),
            fillDarkest: Color(hex: dark ? 0x292929 : 0xD2D2D2),
            border: Color(hex: dark ? 0x3E3E3E : 0xE0E0E0),
            faintBorder: Color(hex: dark ? 0x2A2A2A : 0xEBEBEB),
            danger: Color(hex: 0xF63A3A),
            dangerDarker: Color(hex: 0xC52E2E),
            caution: Color(hex: 0xF08A1E),
            information: Color(hex: 0x1071FF)
        )
    }
}

public enum EnteSpacing {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 20
}

public enum EnteRadius {
    public static let medium: CGFloat = 12
    public static let large: CGFloat = 16
    public static let button: CGFloat = 20
    public static let extraLarge: CGFloat = 28
}

public enum EnteMotion {
    public static let quick = 0.12
}

public enum EnteTypography {
    public static let display2 = Font.system(.largeTitle, design: .rounded, weight: .heavy)
    public static let heading2 = Font.system(.title3, weight: .semibold)
    public static let body = Font.body
    public static let bodyBold = Font.body.weight(.semibold)
    public static let mini = Font.footnote
    public static let avatarExtraSmall = EnteFont.inter(
        size: 8, weight: .medium, relativeTo: .caption2)
    public static let avatarSmall = EnteFont.inter(size: 10, weight: .medium, relativeTo: .caption2)
}

public struct EnteTheme<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let app: EnteApp
    private let content: Content

    public init(app: EnteApp, @ViewBuilder content: () -> Content) {
        self.app = app
        self.content = content()
    }

    public var body: some View {
        let palette = Palette.make(app: app, dark: colorScheme == .dark)
        content
            .environment(\.entePalette, palette)
            .tint(palette.primary)
    }
}

private struct EntePaletteKey: EnvironmentKey {
    static let defaultValue = Palette.make(app: .photos, dark: false)
}

public extension EnvironmentValues {
    var entePalette: Palette {
        get { self[EntePaletteKey.self] }
        set { self[EntePaletteKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
