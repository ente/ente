import SwiftUI

struct FriendPhoto<Photo: View, Avatar: View>: View {
    let post: WidgetPost
    var page = 0
    var now = Date.now
    var isStacked = true
    @ViewBuilder let photo: Photo
    @ViewBuilder let avatar: Avatar

    private static var sliver: CGFloat { 5 }

    private var isAlbum: Bool { post.videos.count > 1 }

    var body: some View {
        if isAlbum && isStacked {
            top.clipShape(card)
                .background { card.shadow(color: .black.opacity(0.45), radius: 3) }
                .padding(.trailing, Self.sliver * 2)
                .background { under(depth: 1, tone: 0.68) }
                .background { under(depth: 2, tone: 0.4) }
        } else {
            top.clipped()
        }
    }

    // The widget's own outline rounds the leading corners, by a radius that differs between
    // versions of iOS.
    private var card: UnevenRoundedRectangle {
        UnevenRoundedRectangle(bottomTrailingRadius: 24, topTrailingRadius: 24, style: .continuous)
    }

    private func under(depth: CGFloat, tone: Double) -> some View {
        card.fill(Color(red: 0.961, green: 0.941, blue: 0.910).opacity(tone))
            .padding(.vertical, 6 * depth)
            .padding(.trailing, Self.sliver * (2 - depth))
    }

    private var top: some View {
        Color.clear
            .overlay { photo }
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.76)],
                    startPoint: UnitPoint(x: 0.5, y: 0.45), endPoint: .bottom)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 7) {
                    if post.videos[page] {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.semibold))
                            .shadow(radius: 3)
                    }
                    if isAlbum { dots }
                }
                .padding(14)
            }
            .overlay(alignment: .bottomLeading) { byline }
            .foregroundStyle(.white)
    }

    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(post.videos.indices, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(index == page ? 1 : 0.45))
                    .frame(width: index == page ? 16 : 6, height: 6)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.black.opacity(0.5), in: Capsule())
    }

    private var byline: some View {
        HStack(spacing: 7) {
            avatar
                .frame(width: 26, height: 26)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1))
            VStack(alignment: .leading, spacing: 1) {
                Text(post.name).font(.subheadline.bold())
                if post.isNamesake {
                    Text(verbatim: "@\(post.username)").font(.caption2)
                }
            }
            Spacer(minLength: 0)
            Text(post.createdAt.postAge(at: now)).font(.caption.weight(.medium))
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(14)
    }
}
