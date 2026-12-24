import EnteComponents
import SwiftUI

struct Wordmark: View {
    let height: CGFloat

    var body: some View {
        Image("Wordmark").resizable().frame(width: height * 844 / 264, height: height)
            .accessibilityLabel(Strings.ente)
    }
}

struct Doodle: View {
    @Environment(\.entePalette) private var palette

    var body: some View {
        palette.background
            .overlay {
                Image("Doodle").resizable().scaledToFill()
                    .foregroundStyle(palette.text.opacity(palette.isDark ? 0.08 : 0.045))
                    .mask { LinearGradient.fade }
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

struct BrandHero: View {
    @Environment(\.entePalette) private var palette

    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.10, green: 0.65, blue: 0.24), palette.primaryDarker],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay {
            Image("Doodle").resizable().scaledToFill().foregroundStyle(.white.opacity(0.14))
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: EnteSpacing.xl) {
                Wordmark(height: 44).foregroundStyle(.white)
                Image("Ducky").resizable().scaledToFit().frame(maxHeight: 168)
                    .accessibilityHidden(true)
            }
            .padding(.bottom, EnteSpacing.lg)
        }
        .clipShape(BottomRounded(radius: 40))
    }
}

private struct BottomRounded: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(
            roundedRect: CGRect(
                x: rect.minX, y: rect.minY - radius, width: rect.width,
                height: rect.height + radius),
            cornerRadius: radius, style: .continuous)
    }
}

struct Mosaic: View {
    @Environment(\.entePalette) private var palette

    var body: some View {
        Canvas { context, size in
            let unit = size.width / 3
            for (index, tile) in Self.tiles.enumerated() {
                let frame = CGRect(
                    x: tile.minX * unit, y: tile.minY * unit,
                    width: tile.width * unit, height: tile.height * unit
                ).insetBy(dx: 2.5, dy: 2.5)
                context.fill(
                    Path(roundedRect: frame, cornerRadius: 12, style: .continuous),
                    with: .color(shades[index % shades.count]))
            }
        }
        .overlay {
            Image("Doodle").resizable().scaledToFill()
                .foregroundStyle(palette.background.opacity(palette.isDark ? 0.35 : 0.6))
        }
        .clipped()
        .mask { LinearGradient.fade }
        .accessibilityHidden(true)
    }

    private var shades: [Color] {
        [0.30, 0.12, 0.18, 0.42, 0.14, 0.24, 0.10].map { palette.primary.opacity($0) }
    }

    private static let tiles = [
        CGRect(x: 0, y: 0, width: 2, height: 1.34),
        CGRect(x: 2, y: 0, width: 1, height: 1.48),
        CGRect(x: 0, y: 1.34, width: 1, height: 0.74),
        CGRect(x: 1, y: 1.34, width: 1, height: 1.48),
        CGRect(x: 2, y: 1.48, width: 1, height: 1.48),
        CGRect(x: 0, y: 2.08, width: 1, height: 1.48),
        CGRect(x: 1, y: 2.82, width: 1, height: 1.48),
        CGRect(x: 2, y: 2.96, width: 1, height: 1.48),
        CGRect(x: 0, y: 3.56, width: 1, height: 1.48),
        CGRect(x: 1, y: 4.3, width: 2, height: 1.34),
    ]
}

extension LinearGradient {
    fileprivate static var fade: LinearGradient {
        LinearGradient(
            stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.7)],
            startPoint: .bottom, endPoint: .top)
    }
}

extension View {
    func doodleList() -> some View {
        listBackdrop { Doodle() }
    }
}
