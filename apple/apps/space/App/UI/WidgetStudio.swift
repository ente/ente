import SwiftUI

private enum WidgetFaceState: Equatable {
    case photo(SpacePost)
    case neutral(LocalizedStringResource)

    var key: String {
        switch self {
        case .photo(let post): return "post-\(post.id)"
        case .neutral(let line): return line.key
        }
    }
}

struct WidgetStageMetrics {
    let width: CGFloat
    let pad: CGFloat = 18
    let top: CGFloat = 16

    var inner: CGFloat { width - pad * 2 }
    var gap: CGFloat { inner * 0.075 }
    var icon: CGFloat { (inner - gap * 3) / 4 }
    var pitchX: CGFloat { icon + gap }
    var pitchY: CGFloat { icon + gap + 8 }
    var smallWidth: CGFloat { icon * 2 + gap }
    var widgetHeight: CGFloat { icon + pitchY }
    var corner: CGFloat { icon * 0.38 }
    var height: CGFloat { top + widgetHeight + 30 }
}

struct WidgetStudio: View {

    let model: SpaceModel

    @Environment(SpaceUI.self) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sizePill

    @State private var draft: Set<String>?
    @State private var shown: WidgetFaceState?
    @State private var wide = false
    @State private var nudge: CGFloat = 0
    @State private var savedFlash = false

    private var chosen: Set<String> { draft ?? model.widgetIDs }
    private var dirty: Bool { chosen != model.widgetIDs }

    private var face: WidgetFaceState {
        if chosen.isEmpty { return .neutral("Choose friends") }
        if let post = model.previewPost(chosen), !post.images.isEmpty { return .photo(post) }
        return .neutral("Nothing new yet")
    }

    private var swap: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity))
    }

    var body: some View {
        GeometryReader { geo in
            let metrics = WidgetStageMetrics(
                width: max(geo.size.width - SpaceMetrics.margin * 2, 220))
            VStack(spacing: 0) {
                header(metrics)
                ScrollView {
                    VStack(alignment: .leading, spacing: Gap.xxl) {
                        picker
                        disclosure
                    }
                    .padding(.horizontal, SpaceMetrics.margin)
                    .padding(.top, Gap.xl)
                    .padding(.bottom, Gap.xxl)
                }
                .scrollIndicators(.hidden)
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Ink.canvas, Ink.canvas.opacity(0)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 16)
                    .allowsHitTesting(false)
                }
            }
        }
        .background(Ink.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { saveBar }
        .navigationTitle("Home Screen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ink.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onAppear {
            if shown == nil { shown = face }
        }
        .onChange(of: face) { _, next in
            present(next)
        }
    }

    private func header(_ metrics: WidgetStageMetrics) -> some View {
        VStack(spacing: Gap.md) {
            stage(metrics)
            HStack(spacing: Gap.md) {
                Text(hint)
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.dust)
                    .frame(maxWidth: .infinity, alignment: .leading)
                sizeSwitch
            }
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.md)
        .padding(.bottom, Gap.sm)
    }

    private var hint: LocalizedStringKey {
        switch shown ?? face {
        case .photo: return "Tap the widget to open the post"
        case .neutral: return "This is what the widget shows now"
        }
    }

    private func stage(_ metrics: WidgetStageMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            WidgetWallpaper()
                .frame(width: metrics.width, height: metrics.height)

            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: metrics.icon * 0.26, style: .continuous)
                    .fill(Ink.glass)
                    .frame(width: metrics.icon, height: metrics.icon)
                    .scaleEffect(wide ? 0.7 : 1)
                    .opacity(wide ? 0 : 1)
                    .offset(
                        x: metrics.pad + CGFloat(2 + index % 2) * metrics.pitchX + (wide ? 36 : 0),
                        y: metrics.top + CGFloat(index / 2) * metrics.pitchY
                    )
                    .accessibilityHidden(true)
            }

            widgetTile(metrics)
                .offset(x: metrics.pad, y: metrics.top)

            Text(verbatim: "Space")
                .font(.spaceTiny)
                .foregroundStyle(Ink.onPhoto)
                .frame(width: wide ? metrics.inner : metrics.smallWidth)
                .offset(x: metrics.pad, y: metrics.top + metrics.widgetHeight + 6)
                .accessibilityHidden(true)
        }
        .frame(width: metrics.width, height: metrics.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                .strokeBorder(Ink.line, lineWidth: 1)
        }
    }

    private func widgetTile(_ metrics: WidgetStageMetrics) -> some View {
        let current = shown ?? face
        let shape = RoundedRectangle(cornerRadius: metrics.corner, style: .continuous)
        return Button {
            tapFace(face)
        } label: {
            ZStack {
                WidgetFace(state: current, model: model)
                    .id(current.key)
                    .transition(swap)
            }
            .frame(width: wide ? metrics.inner : metrics.smallWidth, height: metrics.widgetHeight)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .shadow(color: Ink.scrim, radius: 14, y: 8)
        .offset(x: nudge)
        .accessibilityLabel(faceLabel(current))
        .accessibilityHint(faceHint(current))
    }

    private var sizeSwitch: some View {
        HStack(spacing: 0) {
            sizeOption("Small", spoken: "Small widget", false)
            sizeOption("Medium", spoken: "Medium widget", true)
        }
        .padding(Gap.hair)
        .background(Ink.lifted, in: Capsule())
    }

    private func sizeOption(
        _ title: LocalizedStringKey, spoken: LocalizedStringKey, _ value: Bool
    ) -> some View {
        let selected = wide == value
        return Button {
            guard !selected else { return }
            Haptics.tick()
            withAnimation(reduceMotion ? .fade : .lively) { wide = value }
        } label: {
            Text(title)
                .font(.spaceSmall)
                .foregroundStyle(selected ? Ink.canvas : Ink.dust)
                .padding(.horizontal, Gap.md)
                .frame(height: 44)
                .background {
                    if selected {
                        Capsule().fill(Ink.paper)
                            .matchedGeometryEffect(id: "size", in: sizePill)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func faceLabel(_ state: WidgetFaceState) -> LocalizedStringKey {
        switch state {
        case .photo(let post):
            let name = model.spokenName(post.author)
            return post.isVideo
                ? "Widget preview. \(name), video, \(post.spokenAge)"
                : "Widget preview. \(name), photo, \(post.spokenAge)"
        case .neutral(let line):
            return "Widget preview. \(line)"
        }
    }

    private func faceHint(_ state: WidgetFaceState) -> LocalizedStringKey {
        switch state {
        case .photo: return "Opens the post"
        case .neutral: return "Opens these settings, where you already are"
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            heading("Who appears", "Only confirmed friends. They won’t be notified.")

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: Gap.lg
            ) {
                ForEach(model.friends) { person in
                    faceCell(person)
                }
            }

        }
    }

    private func faceCell(_ person: SpacePerson) -> some View {
        let on = chosen.contains(person.id)
        return Button {
            toggle(person)
        } label: {
            VStack(spacing: Gap.sm) {
                Face(person: person, size: 70, ring: on ? Ink.leaf : Ink.line)
                    .saturation(on ? 1 : 0.3)
                    .overlay(alignment: .bottomTrailing) {
                        if on {
                            Image(systemName: "checkmark")
                                .font(.spaceIcon(.small, weight: .heavy))
                                .foregroundStyle(Ink.canvas)
                                .frame(width: 24, height: 24)
                                .background(Ink.leaf, in: Circle())
                                .overlay { Circle().strokeBorder(Ink.canvas, lineWidth: 2) }
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                VStack(spacing: Gap.hair) {
                    Text(person.name)
                        .font(.spaceLabel)
                        .foregroundStyle(on ? Ink.paper : Ink.dust)
                    if model.isNamesake(person) {
                        Text(verbatim: "@\(person.username)")
                            .font(.spaceTiny)
                            .foregroundStyle(Ink.dust)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Gap.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .accessibilityLabel(model.spokenName(person))
        .accessibilityValue(on ? "Chosen" : "Not chosen")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var disclosure: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            Squiggle()
                .stroke(Ink.faint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 72, height: 8)
                .accessibilityHidden(true)
            Text(
                "To add the widget, press and hold the Space icon on your Home Screen and pick a size, or find Space in the widget gallery."
            )
            Text("Anyone who can see your Home Screen can see these photos.")
            Text("After you remove a friend, iOS may keep showing their last photo for a while.")
        }
        .font(.spaceProse)
        .foregroundStyle(Ink.dust)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func heading(
        _ title: LocalizedStringKey, _ detail: LocalizedStringKey
    ) -> some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Text(title)
                .font(.spaceTitle)
                .foregroundStyle(Ink.paper)
            Text(detail)
                .font(.spaceLabel)
                .foregroundStyle(Ink.dust)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var savedNames: String {
        ListFormatter.localizedString(
            byJoining: model.friends
                .filter { model.widgetIDs.contains($0.id) }
                .map { model.plainName($0) })
    }

    private var statusLine: LocalizedStringKey {
        if savedFlash { return "Widget selection saved" }
        if dirty {
            return chosen.isEmpty
                ? "No friends, not saved yet." : "\(chosen.count) friends, not saved yet."
        }
        let names = savedNames
        return names.isEmpty
            ? "Choose friends to fill this widget."
            : "Selected \(names)."
    }

    private var saveBar: some View {
        HStack(spacing: Gap.lg) {
            HStack(alignment: .firstTextBaseline, spacing: Gap.xs) {
                if savedFlash {
                    Image(systemName: "checkmark.circle.fill")
                        .transition(.scale.combined(with: .opacity))
                }
                Text(statusLine)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.spaceSmall)
            .foregroundStyle(savedFlash ? Ink.leaf : Ink.dust)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                save()
            } label: {
                Text(savedFlash ? "Saved" : "Save")
                    .font(.spaceName)
                    .foregroundStyle(dirty ? Ink.onAccent : Ink.dust)
                    .padding(.horizontal, Gap.xxl)
                    .frame(height: 48)
                    .background(dirty ? Ink.accent : Ink.lifted, in: Capsule())
            }
            .buttonStyle(.press)
            .disabled(!dirty)
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.md)
        .padding(.bottom, Gap.md)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(Ink.line).frame(height: 1)
        }
        .animation(.settle, value: dirty)
        .animation(.settle, value: savedFlash)
    }

    private func toggle(_ person: SpacePerson) {
        var next = chosen
        if next.contains(person.id) {
            next.remove(person.id)
        } else {
            next.insert(person.id)
        }
        savedFlash = false
        Haptics.tick()
        withAnimation(.pop) { draft = next }
    }

    private func save() {
        guard dirty else { return }
        model.saveWidget(chosen)
        draft = nil
        Haptics.success()
        savedFlash = true
        Task {
            try? await Task.sleep(for: .milliseconds(1800))
            savedFlash = false
        }
    }

    private func tapFace(_ state: WidgetFaceState) {
        switch state {
        case .photo(let post):
            Haptics.tap()
            ui.jumpToPost(post.id, in: model)
        case .neutral:
            Haptics.tick()
            guard !reduceMotion else { return }
            withAnimation(.pop) { nudge = 9 }
            Task {
                try? await Task.sleep(for: .milliseconds(110))
                withAnimation(.lively) { nudge = 0 }
            }
        }
    }

    private func present(_ next: WidgetFaceState) {
        withAnimation(reduceMotion ? .fade : .lively) { shown = next }
    }
}

private struct WidgetFace: View {
    let state: WidgetFaceState
    let model: SpaceModel

    var body: some View {
        switch state {
        case .photo(let post): photo(post)
        case .neutral(let line): neutral(line)
        }
    }

    private func photo(_ post: SpacePost) -> some View {
        FriendPhoto(post: model.widgetCopy(post)) {
            Picture(id: post.images[0])
        } avatar: {
            Face(person: post.author, size: 26)
        }
        .background(WidgetArt.ground)
    }

    private func neutral(_ line: LocalizedStringResource) -> some View {
        VStack(spacing: Gap.md) {
            Image.space.resizable().frame(width: 58, height: 58)
                .clipShape(
                    RoundedRectangle(cornerRadius: Corner.md))
            Text(line)
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(Ink.onPhoto)
        }
        .padding(.horizontal, Gap.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WidgetArt.ground)
    }
}

enum WidgetArt {
    fileprivate static let wallpaper = [
        Color(red: 0.10, green: 0.10, blue: 0.24),
        Color(red: 0.33, green: 0.17, blue: 0.31),
        Color(red: 0.78, green: 0.44, blue: 0.30),
    ]
    fileprivate static let glow = [Color.white.opacity(0.22), .clear]
    static let ground = LinearGradient(
        colors: [Color(red: 0.06, green: 0.2, blue: 0.12), .black], startPoint: .topLeading,
        endPoint: .bottomTrailing)
}

struct WidgetWallpaper: View {
    var body: some View {
        LinearGradient(
            colors: WidgetArt.wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay {
            RadialGradient(
                colors: WidgetArt.glow,
                center: UnitPoint(x: 0.85, y: 0.1), startRadius: 0, endRadius: 220)
        }
        .accessibilityHidden(true)
    }
}
