import SwiftUI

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
                let request = request
                guard request.pixels != .zero else { return }
                let isUp = image != nil
                // A picture that is already up can wait for a moving frame to settle.
                if isUp { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled else { return }
                let image = await pictures.image(request.id, filling: request.pixels)
                guard !Task.isCancelled else { return }
                isMissing = image == nil
                guard let image else { return }
                // A fade from one picture to its sharper copy lets the background show through.
                withAnimation(isUp ? nil : .fade) { loaded = (request.id, image) }
            }
    }
}

struct Face: View {
    let person: SpacePerson
    var size: CGFloat = 40
    var ring: Color?

    var body: some View {
        face
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay { Circle().strokeBorder(Ink.glass, lineWidth: 0.5) }
            .padding(ring == nil ? 0 : Gap.xs)
            .overlay {
                if let ring { Circle().strokeBorder(ring, lineWidth: 2) }
            }
            .accessibilityHidden(true)
    }
}

extension Face {
    @ViewBuilder private var face: some View {
        if person.avatar.isEmpty {
            Text(person.initial)
                .font(.system(size: size * 0.42, weight: .heavy, design: .rounded))
                .foregroundStyle(Ink.paper)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Ink.lifted)
        } else {
            Picture(id: person.avatar)
        }
    }
}

struct StrangerFace: View {
    let username: String
    var size: CGFloat = 40

    var body: some View {
        Text(username.prefix(1).uppercased())
            .font(.system(size: size * 0.42, weight: .heavy, design: .rounded))
            .foregroundStyle(Ink.dust)
            .frame(width: size, height: size)
            .background(Ink.raised, in: Circle())
            .overlay {
                Circle().strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            }
            .accessibilityHidden(true)
    }
}

struct PersonName: View {
    let person: SpacePerson
    var isMe = false
    var isNamesake = false
    var font = Font.spaceName

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Gap.xs) {
            Text(isMe ? String(localized: "You") : person.name)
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
        .accessibilityLabel(isNamesake ? "\(person.name), \(person.username)" : person.name)
    }
}

extension PersonName {
    init(person: SpacePerson, model: SpaceModel, font: Font = .spaceName) {
        self.init(
            person: person, isMe: person.id == model.me.id, isNamesake: model.isNamesake(person),
            font: font)
    }
}

struct CommentLine: View {
    let author: PersonName
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Gap.md) {
            Face(person: author.person, size: 32)
            VStack(alignment: .leading, spacing: Gap.hair) {
                author
                Text(text)
                    .font(.spaceProse)
                    .foregroundStyle(Ink.paper)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.pop, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressStyle {
    static var press: PressStyle { PressStyle() }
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

    private var ready: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
                    .font(.spaceIcon(.medium, weight: .heavy))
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
            .foregroundStyle(Ink.accent)
            .frame(minHeight: 44)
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

    // A second finger can take a drag away, and then it never ends.
    func onLostDrag(
        _ isDragging: Bool, _ axis: Binding<Axis?>, putBack: @escaping () -> Void
    ) -> some View {
        onChange(of: isDragging) {
            guard !isDragging, axis.wrappedValue != nil else { return }
            axis.wrappedValue = nil
            withAnimation(.settle, putBack)
        }
    }

    func keeping(
        _ draft: SpaceModel.Draft, in model: SpaceModel, _ text: Binding<String>
    ) -> some View {
        modifier(KeptDraft(draft: draft, model: model, text: text))
    }
}

// Words that were not sent, because the server refused them or the screen was left, are there
// again the next time.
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

struct Squiggle: Shape {
    var waves: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step = rect.width / (waves * 2)
        var x = rect.minX
        var up = true
        path.move(to: CGPoint(x: x, y: rect.midY))
        while x < rect.maxX - 0.5 {
            let next = min(x + step, rect.maxX)
            path.addQuadCurve(
                to: CGPoint(x: next, y: rect.midY),
                control: CGPoint(x: (x + next) / 2, y: up ? rect.minY : rect.maxY))
            x = next
            up.toggle()
        }
        return path
    }
}

struct HeartMark: Identifiable, Equatable {
    let id = UUID()
    let point: CGPoint
}

@MainActor
@Observable
final class Hearts {
    private(set) var marks: [HeartMark] = []

    func pop(at point: CGPoint) {
        let mark = HeartMark(point: point)
        marks.append(mark)
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            marks.removeAll { $0.id == mark.id }
        }
    }
}

struct HeartLayer: View {
    let hearts: Hearts

    var body: some View {
        ZStack {
            ForEach(hearts.marks) { HeartPop(mark: $0) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct HeartPop: View {
    private static let burst: CGFloat = 86

    let mark: HeartMark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    @State private var gone = false

    private var tilt: Double {
        Double(mark.point.x.truncatingRemainder(dividingBy: 24)) - 12
    }

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: Self.burst))
            .foregroundStyle(Ink.ember)
            .shadow(color: Ink.scrim, radius: 14, y: 6)
            .scaleEffect(landed || reduceMotion ? 1 : 0.2)
            .rotationEffect(.degrees(landed || reduceMotion ? tilt : tilt * 3))
            .opacity(gone || !landed ? 0 : 1)
            .offset(y: gone && !reduceMotion ? -64 : 0)
            .position(mark.point)
            .onAppear {
                withAnimation(reduceMotion ? .fade : .pop) { landed = true }
                withAnimation(.fade.delay(0.45)) { gone = true }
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
        .accessibilityElement(children: .ignore)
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

struct SpaceToastView: View {
    let toast: SpaceToast

    var body: some View {
        HStack(spacing: Gap.sm) {
            Image(systemName: toast.symbol)
                .font(.spaceIcon(.medium, weight: .bold))
                .foregroundStyle(toast.tint)
            Text(toast.text)
                .font(.spaceLabel)
                .foregroundStyle(Ink.paper)
                .lineLimit(2)
            if toast.chatFriendID != nil {
                Image(systemName: "chevron.right")
                    .font(.spaceIcon(.small, weight: .bold))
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
