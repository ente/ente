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
            Text(isMe ? String(localized: "You") : person.displayName)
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

struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.pop, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressStyle {
    static var press: PressStyle { PressStyle() }
}

struct SpaceButton: View {
    enum Style { case primary, secondary, pill, quiet, destructive }

    let title: LocalizedStringKey
    var style: Style = .primary
    var symbol: String?
    var enabled = true
    var loading = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Gap.sm) {
                if loading {
                    ProgressView().controlSize(.small).tint(foreground)
                } else if let symbol {
                    Image(systemName: symbol)
                }
                Text(title)
            }
            .font(style == .quiet || style == .pill ? .spaceLabel : .spaceName)
            .foregroundStyle(foreground)
            .padding(.horizontal, style == .pill ? Gap.lg : Gap.xl)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight)
            .background { if let bg = background { Capsule().fill(bg) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .disabled(!enabled || loading)
        .animation(.fade, value: enabled)
    }

    private var fullWidth: Bool { style == .primary || style == .secondary }
    private var minHeight: CGFloat { style == .quiet || style == .pill ? 44 : 56 }

    private var foreground: Color {
        if !enabled && style != .quiet { return Ink.faint }
        switch style {
        case .primary: return Ink.canvas
        case .secondary, .pill: return Ink.paper
        case .quiet: return Ink.dust
        case .destructive: return Ink.ember
        }
    }

    private var background: Color? {
        switch style {
        case .primary: return enabled ? Ink.paper : Ink.lifted
        case .secondary, .pill: return Ink.lifted
        case .quiet, .destructive: return nil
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
        let title: LocalizedStringKey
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
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button {
                    guard !selected else { return }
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

struct AudienceTag: View {
    let audience: Audience
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: Gap.xs) {
            Image(systemName: audience.symbol).imageScale(.small)
            Text(text)
        }
        .font(.spaceSmall)
        .foregroundStyle(audience.tint)
        .accessibilityElement(children: .combine)
    }
}

struct AudienceField: View {
    @Binding var text: String
    let audience: Audience
    let prompt: LocalizedStringKey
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
            .buttonStyle(.press)
            .disabled(!ready)
            .accessibilityLabel(audience == .friends ? "Post comment" : "Send privately")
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
    let text: LocalizedStringKey
    let retry: () async -> Void

    var body: some View {
        HStack(spacing: Gap.sm) {
            Text(text).font(.spaceWhisper).foregroundStyle(Ink.dust)
            Button("Try again") {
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
        .accessibilityLabel("Photo \(index + 1) of \(count)")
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
            .accessibilityLabel("Video")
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
            .frame(minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(post.likes) likes")
        } else {
            Button {
                Haptics.tap()
                model.toggleLike(post.id)
            } label: {
                Image(systemName: post.liked ? "heart.fill" : "heart")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(post.liked ? Ink.ember : Ink.paper)
                    .symbolEffect(.bounce, value: post.liked)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.press)
            .accessibilityLabel(post.liked ? "Unlike" : "Like")
        }
    }
}

struct UnavailablePost: View {
    let author: String

    var body: some View {
        VStack(spacing: Gap.sm) {
            Image(systemName: "eye.slash").font(.title3).foregroundStyle(Ink.faint)
            Text("This post is unavailable").font(.spaceLabel).foregroundStyle(Ink.dust)
            Text("\(author) removed it or changed who can see it.")
                .font(.spaceWhisper)
                .foregroundStyle(Ink.faint)
                .multilineTextAlignment(.center)
        }
        .padding(Gap.lg)
        .frame(maxWidth: .infinity, minHeight: 140)
        .background {
            RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.2, dash: [6, 6]))
        }
        .accessibilityElement(children: .combine)
    }
}

struct SpaceToastView: View {
    let toast: SpaceToast

    var body: some View {
        HStack(spacing: Gap.sm) {
            Image(systemName: toast.symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(toast.tint)
            Text(toast.text)
                .font(.spaceLabel)
                .foregroundStyle(Ink.paper)
                .lineLimit(2)
            if toast.chatFriendID != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Ink.dust)
            }
        }
        .padding(.horizontal, Gap.lg).padding(.vertical, Gap.md)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(toast.tint.edge, lineWidth: 1) }
        .shadow(color: Ink.scrim, radius: 16, y: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(toast.text)
    }
}

struct HeartPop: View {
    let trigger: Int
    @State private var shown = false

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 76))
            .foregroundStyle(Ink.ember)
            .shadow(color: Ink.scrim, radius: 12, y: 4)
            .scaleEffect(shown ? 1 : 0.3)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: trigger) {
                guard trigger > 0 else { return }
                withAnimation(.pop) { shown = true }
                try? await Task.sleep(for: .milliseconds(500))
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
            "Log out of Space?", isPresented: isPresented, titleVisibility: .visible
        ) {
            Button("Log out", role: .destructive, action: perform)
        } message: {
            if endsSessions {
                Text("This signs you out of Space on the web and on your other devices too.")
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
