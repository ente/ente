import SwiftUI
import UIKit

@MainActor
enum Haptics {
    static func tick() { UISelectionFeedbackGenerator().selectionChanged() }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func thud() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }

    static func heart() {
        tap()
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            thud()
        }
    }
}

struct Picture: View {
    private struct Request: Equatable {
        let id: String
        let pixels: CGSize
        let attempt: Int
    }

    let id: String
    var alignment = Alignment.center
    @Environment(SpacePictures.self) private var pictures
    @Environment(\.displayScale) private var displayScale
    @State private var size = CGSize.zero
    @State private var loaded: (id: String, image: UIImage)?
    @State private var isMissing = false

    private var image: UIImage? {
        if let loaded, loaded.id == id { return loaded.image }
        return pictures.decoded(id)
    }

    private var request: Request {
        Request(
            id: id,
            pixels: CGSize(width: size.width * displayScale, height: size.height * displayScale),
            attempt: isMissing ? pictures.attempt : 0)
    }

    var body: some View {
        Ink.raised
            .overlay(alignment: alignment) {
                if let blur = pictures.blur(id) {
                    Image(uiImage: blur).resizable().interpolation(.high).scaledToFill()
                }
            }
            .overlay(alignment: alignment) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                size = $0
            }
            .task(id: request) {
                guard request.pixels != .zero else { return }
                let isUp = image != nil
                if isUp { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled else { return }
                let decoded = await pictures.image(request.id, filling: request.pixels)
                guard !Task.isCancelled else { return }
                isMissing = decoded == nil
                guard let decoded else { return }
                withAnimation(isUp ? nil : .fade) { loaded = (request.id, decoded) }
            }
    }
}

struct Face: View {
    let person: Person
    var size: CGFloat = 40
    var ring: Color?

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay {
                if person.isStranger {
                    Circle().strokeBorder(
                        Ink.faint, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                } else {
                    Circle().strokeBorder(Ink.glass, lineWidth: 0.5)
                }
            }
            .padding(ring == nil ? 0 : Gap.xs)
            .overlay { if let ring { Circle().strokeBorder(ring, lineWidth: 2) } }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        if person.avatar.isEmpty {
            Text(person.initial)
                .font(.system(size: size * 0.42, weight: .heavy, design: .rounded))
                .foregroundStyle(person.isStranger ? Ink.dust : Ink.paper)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(person.isStranger ? Ink.raised : Ink.lifted)
        } else {
            Picture(id: person.avatar)
        }
    }
}

struct PersonName: View {
    let person: Person
    var isMe = false
    var isNamesake = false
    var font = Font.spaceName

    init(person: Person, model: SpaceModel, font: Font = .spaceName) {
        self.person = person
        self.isMe = person.id == model.me.id
        self.isNamesake = model.isNamesake(person)
        self.font = font
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Gap.xs) {
            Text(isMe ? Strings.you : person.displayName)
                .font(font)
                .foregroundStyle(Ink.paper)
            if isNamesake {
                Text(verbatim: "@\(person.username)")
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.dust)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isNamesake ? "\(person.displayName), \(person.username)" : person.displayName)
    }
}

struct ScreenHeader<Trailing: View>: View {
    let title: String
    let whisper: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.hair) {
            HStack(spacing: Gap.md) {
                Text(title).font(.spaceHero).foregroundStyle(Ink.paper)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                trailing
            }
            Text(whisper ?? " ")
                .font(.spaceWhisper).foregroundStyle(Ink.dust)
                .opacity(whisper == nil ? 0 : 1)
                .accessibilityHidden(whisper == nil)
        }
    }
}

struct GlassIcon: View {
    let symbol: String
    var size: CGFloat = 44
    var tint = Ink.paper

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(.ultraThinMaterial, in: Circle())
            .overlay { Circle().strokeBorder(Ink.line, lineWidth: 1) }
            .contentShape(Circle())
    }
}

struct SegmentedPill<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var symbol: String?
        var tint: Color = Ink.paper
        var onTint: Color = Ink.canvas
        var badge: Int = 0
        var id: Value { value }
    }

    @Binding var selection: Value
    let options: [Option]
    var expand = true
    var container: Color = Ink.lifted
    var onReselect: (() -> Void)?
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button {
                    if selected {
                        onReselect?()
                        return
                    }
                    Haptics.tick()
                    withAnimation(.lively) { selection = option.value }
                } label: {
                    HStack(spacing: Gap.xs) {
                        if let symbol = option.symbol {
                            Image(systemName: symbol)
                                .imageScale(.small)
                                .overlay(alignment: .topTrailing) {
                                    if option.badge > 0 {
                                        Circle().fill(Ink.violet)
                                            .frame(width: 8, height: 8)
                                            .offset(x: 5, y: -4)
                                    }
                                }
                        }
                        Text(option.title).fixedSize()
                    }
                    .font(.spaceLabel)
                    .foregroundStyle(selected ? option.onTint : Ink.dust)
                    .padding(.horizontal, Gap.md)
                    .frame(maxWidth: expand ? .infinity : nil, minHeight: 44)
                    .background {
                        if selected {
                            Capsule().fill(option.tint).matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(Gap.hair)
        .background(container, in: Capsule())
    }
}

struct AudienceField: View {
    @Binding var text: String
    let audience: Audience
    let prompt: String
    var focus: FocusState<Bool>.Binding
    let send: () -> Void

    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: Gap.xs) {
            TextField(
                "", text: $text, prompt: Text(prompt).foregroundStyle(Ink.dust), axis: .vertical
            )
            .lineLimit(1...4)
            .font(.spaceProse)
            .foregroundStyle(Ink.paper)
            .tint(audience.tint)
            .limited($text)
            .focused(focus)
            .accessibilityLabel(Text(prompt))
            .padding(.vertical, Gap.md)
            .padding(.leading, Gap.lg)

            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(audience.onTint)
                    .frame(width: 34, height: 34)
                    .background(ready ? audience.tint : Ink.faint, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .accessibilityLabel(
                audience == .friends ? Strings.postCommentAction : Strings.sendPrivatelyAction)
        }
        .background(Ink.lifted, in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                .strokeBorder(audience.tint.opacity(0.6), lineWidth: 1.2)
        }
        .animation(.settle, value: audience)
    }
}

struct LoadFailure: View {
    let text: String
    let retry: () async -> Void

    var body: some View {
        HStack(spacing: Gap.sm) {
            Text(text).font(.spaceWhisper).foregroundStyle(Ink.dust)
            Button(Strings.tryAgain) {
                Haptics.tap()
                Task { await retry() }
            }
            .font(.spaceSmall)
            .foregroundStyle(Ink.paper)
            .frame(minHeight: 44)
        }
    }
}

struct CarouselDots: View {
    let count: Int
    let index: Int

    var body: some View {
        HStack(spacing: Gap.xs) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(Ink.onPhoto.opacity(i == index ? 1 : 0.45))
                    .frame(width: i == index ? 16 : 6, height: 6)
            }
        }
        .animation(.settle, value: index)
        .padding(.horizontal, Gap.sm).padding(.vertical, Gap.xs)
        .background(Ink.scrim, in: Capsule())
        .accessibilityLabel(Strings.photoPosition(index + 1, of: count))
    }
}

struct VideoBadge: View {
    var body: some View {
        Image(systemName: "play.fill")
            .imageScale(.small)
            .font(.spaceTiny)
            .foregroundStyle(Ink.onPhoto)
            .padding(Gap.sm)
            .background(Ink.scrim, in: Circle())
            .accessibilityLabel(Strings.video)
    }
}

struct LikeMark: View {
    let post: Post
    let model: SpaceModel

    var body: some View {
        if model.isMine(post) {
            HStack(spacing: Gap.xs) {
                Image(systemName: "heart.fill").foregroundStyle(Ink.faint)
                Text(post.likes, format: .number).foregroundStyle(Ink.dust)
            }
            .font(.spaceLabel)
            .frame(minHeight: 44, alignment: .top)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Strings.likesCount(Int(post.likes)))
        } else {
            Button {
                Haptics.tap()
                model.toggleLike(post.id)
            } label: {
                Image(systemName: post.liked ? "heart.fill" : "heart")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(post.liked ? Ink.ember : Ink.paper)
                    .symbolEffect(.bounce, value: post.liked)
                    .frame(minWidth: 44, minHeight: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(post.liked ? Strings.unlike : Strings.like)
        }
    }
}

struct HeartPop: View {
    let trigger: Int
    @State private var shown = false

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 72))
            .foregroundStyle(Ink.ember)
            .scaleEffect(shown ? 1 : 0.3)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: trigger) {
                guard trigger > 0 else { return }
                withAnimation(.pop) { shown = true }
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(.fade) { shown = false }
            }
    }
}

extension View {
    func limited(_ text: Binding<String>) -> some View {
        onChange(of: text.wrappedValue) { _, typed in
            let scalars = typed.unicodeScalars
            let limit = Int(SpaceModel.limits.maxTextChars)
            if scalars.count > limit { text.wrappedValue = String(scalars.prefix(limit)) }
        }
    }

    func keeping(
        _ draft: SpaceModel.Draft, in model: SpaceModel, _ text: Binding<String>
    ) -> some View {
        modifier(KeptDraft(draft: draft, model: model, text: text))
    }

    func logOutDialog(
        isPresented: Binding<Bool>, endsSessions: Bool = true, perform: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            Strings.logOutTitle, isPresented: isPresented, titleVisibility: .visible
        ) {
            Button(Strings.logOut, role: .destructive, action: perform)
        } message: {
            if endsSessions {
                Text(Strings.logOutBody)
            }
        }
    }
}

private struct KeptDraft: ViewModifier {
    let draft: SpaceModel.Draft
    let model: SpaceModel
    @Binding var text: String
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isShown = true
                restore()
            }
            .onChange(of: model.unsent[draft]) { if isShown { restore() } }
            .onDisappear {
                isShown = false
                model.keep(text, as: draft)
                text = ""
            }
    }

    private func restore() {
        guard let unsent = model.takeUnsent(draft) else { return }
        text = text.isEmpty ? unsent : unsent + "\n" + text
    }
}
