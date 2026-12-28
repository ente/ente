import SwiftUI

struct FriendsScreen: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var faces
    @State private var joined: [String] = []
    @State private var fresh: String?

    private var people: [SpacePerson] {
        Self.order(model.friends, joined: joined, unread: model.unreadIDs)
    }

    // New friends first, then those with something new. `joined` can name someone twice.
    static func order(
        _ friends: [SpacePerson], joined: [String], unread: Set<String>
    ) -> [SpacePerson] {
        func place(_ person: SpacePerson) -> Int {
            joined.firstIndex(of: person.id)
                ?? (unread.contains(person.id) ? joined.count : joined.count + 1)
        }
        return friends.enumerated()
            .sorted { (place($0.element), $0.offset) < (place($1.element), $1.offset) }
            .map(\.element)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.md) {
                header

                ForEach(model.requests) { request in
                    FriendsRequestCard(
                        person: request.person, faces: faces,
                        accept: { accept(request) }, decline: { decline(request) }
                    )
                    .transition(
                        AnyTransition.asymmetric(
                            insertion: .opacity,
                            removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .top))))
                }

                if people.isEmpty {
                    empty
                } else {
                    ForEach(people) { person in
                        FriendsRow(
                            person: person, model: model, fresh: fresh == person.id, faces: faces,
                            poke: { poke(person) }
                        )
                        .transition(
                            AnyTransition.asymmetric(
                                insertion: .scale(scale: 0.9).combined(with: .opacity),
                                removal: .opacity))
                    }
                }

                if !model.sent.isEmpty { waiting }

                homeScreenCard

                if !people.isEmpty {
                    Text("Hold a face to poke")
                        .font(.spaceWhisper)
                        .foregroundStyle(Ink.dust)
                        .frame(maxWidth: .infinity)
                        .padding(.top, Gap.sm)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, SpaceMetrics.margin)
            .padding(.top, Gap.sm)
            .padding(.bottom, SpaceMetrics.barClearance + Gap.md)
        }
        .scrollIndicators(.hidden)
        .refreshable { await model.pullToRefresh() }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 1)
                    .background(Ink.canvas, ignoresSafeAreaEdges: .top)
                LinearGradient(
                    colors: [Ink.canvas, Ink.canvas.opacity(0)], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 14)
            }
            .allowsHitTesting(false)
        }
    }

    private var summary: String {
        guard !people.isEmpty else { return String(localized: "Your people gather here") }
        let unread = people.count { model.unreadIDs.contains($0.id) }
        return unread == 0
            ? String(localized: "\(people.count) friends")
            : String(localized: "\(people.count) friends. \(unread) have something new.")
    }

    private var header: some View {
        HStack(spacing: Gap.md) {
            VStack(alignment: .leading, spacing: Gap.xs) {
                Text("Friends")
                    .font(.spaceHero)
                    .foregroundStyle(Ink.paper)
                Text(summary)
                    .font(.spaceWhisper)
                    .foregroundStyle(Ink.dust)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                ui.adding = true
            } label: {
                GlassIcon(symbol: "person.badge.plus")
            }
            .buttonStyle(.press)
            .accessibilityLabel("Add a friend")
        }
        .padding(.bottom, Gap.sm)
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            Text("Waiting")
                .font(.spaceTitle)
                .foregroundStyle(Ink.paper)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.sent) { request in
                FriendsSentRow(person: request.person) {
                    Haptics.tap()
                    withAnimation(.settle) { _ = model.cancel(request.id) }
                }
                .transition(.opacity)
            }
        }
        .padding(.top, Gap.md)
    }

    private var empty: some View {
        VStack(spacing: Gap.lg) {
            Squiggle()
                .stroke(Ink.faint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: 88, height: 10)
            Text("No friends here yet")
                .font(.spaceTitle)
                .foregroundStyle(Ink.paper)
            Text("Space is for people you know. When one of them asks, they show up here.")
                .font(.spaceProse)
                .foregroundStyle(Ink.dust)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Gap.xxl)
        .accessibilityElement(children: .combine)
    }

    private var homeScreenCard: some View {
        let chosen = model.friends.filter { model.widgetIDs.contains($0.id) }
        return Button {
            Haptics.tap()
            ui.openWidgetStudio()
        } label: {
            HStack(spacing: Gap.lg) {
                if chosen.isEmpty {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.spaceIcon(.medium))
                        .foregroundStyle(Ink.leaf)
                        .frame(width: 40, height: 40)
                        .background(Ink.lifted, in: Circle())
                } else {
                    HStack(spacing: -Gap.md) {
                        ForEach(chosen.prefix(4)) { person in
                            Face(person: person, size: 36)
                                .padding(Gap.hair)
                                .background(Ink.canvas, in: Circle())
                        }
                    }
                }
                VStack(alignment: .leading, spacing: Gap.hair) {
                    Text("On your Home Screen")
                        .font(.spaceName)
                        .foregroundStyle(Ink.paper)
                    Group {
                        if chosen.isEmpty {
                            Text("Nobody yet. Choose friends.")
                        } else {
                            ViewThatFits(in: .horizontal) {
                                Text(
                                    chosen.map { model.plainName($0) }.formatted(.list(type: .and)))
                                Text("\(chosen.count) friends")
                            }
                        }
                    }
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.dust)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.spaceIcon(.small, weight: .bold))
                    .foregroundStyle(Ink.dust)
            }
            .padding(Gap.lg)
            .overlay {
                RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                    .strokeBorder(Ink.line, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .padding(.top, Gap.md)
        .accessibilityHint("Choose whose photos appear there")
    }

    private func accept(_ request: SpaceRequest) {
        let person = request.person
        Haptics.success()
        withAnimation(reduceMotion ? .settle : .lively) {
            joined.insert(person.id, at: 0)
            fresh = person.id
            _ = model.accept(request.id)
        }
        Task {
            try? await Task.sleep(for: .seconds(2.6))
            if fresh == person.id {
                withAnimation(.settle) { fresh = nil }
            }
        }
    }

    private func decline(_ request: SpaceRequest) {
        withAnimation(.settle) { _ = model.decline(request.id) }
    }

    private func poke(_ person: SpacePerson) {
        Haptics.knock()
        model.poke(person.id)
        ui.sayPoked(person, in: model)
    }
}

private struct FriendsSentRow: View {
    let person: SpacePerson
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: Gap.lg) {
            StrangerFace(username: person.username, size: 44)
            Text(verbatim: "@\(person.username)")
                .font(.spaceName)
                .foregroundStyle(Ink.paper)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: cancel) {
                Text("Cancel")
                    .font(.spaceLabel)
                    .foregroundStyle(Ink.paper)
                    .padding(.horizontal, Gap.lg)
                    .frame(height: 44)
                    .background(Ink.lifted, in: Capsule())
            }
            .buttonStyle(.press)
            .accessibilityLabel("Cancel request to \(person.username)")
        }
        .padding(Gap.md)
        .background(Ink.raised, in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
    }
}

private struct FriendsRequestCard: View {
    let person: SpacePerson
    let faces: Namespace.ID
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            Text("Wants to be friends")
                .font(.spaceTiny)
                .textCase(.uppercase)
                .kerning(0.6)
                .foregroundStyle(Ink.dust)

            HStack(spacing: Gap.lg) {
                StrangerFace(username: person.username, size: 56)
                    .matchedGeometryEffect(id: person.id, in: faces)
                VStack(alignment: .leading, spacing: Gap.hair) {
                    Text(verbatim: "@\(person.username)")
                        .font(.spaceName)
                        .foregroundStyle(Ink.paper)
                    Text("You'll see their name and photos once you accept.")
                        .font(.spaceSmall)
                        .foregroundStyle(Ink.dust)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: Gap.md) {
                Button(action: decline) {
                    Text("Not now")
                        .font(.spaceLabel)
                        .foregroundStyle(Ink.dust)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .overlay { Capsule().strokeBorder(Ink.line, lineWidth: 1) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.press)
                .accessibilityLabel("Not now, \(person.username)")

                Button(action: accept) {
                    HStack(spacing: Gap.xs) {
                        Image(systemName: "checkmark")
                            .font(.spaceIcon(.small, weight: .heavy))
                        Text("Accept").font(.spaceName)
                    }
                    .foregroundStyle(Ink.canvas)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(Ink.leaf, in: Capsule())
                }
                .buttonStyle(.press)
                .accessibilityLabel("Accept \(person.username)")
            }
        }
        .padding(Gap.lg)
        .background(Ink.lifted, in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
    }
}

private struct FriendsRow: View {
    let person: SpacePerson
    let model: SpaceModel
    let fresh: Bool
    let faces: Namespace.ID
    let poke: () -> Void
    @Environment(SpaceUI.self) private var ui

    private var unread: Bool { model.unreadIDs.contains(person.id) }

    private var latest: SpacePost? {
        model.posts.first { $0.author.id == person.id && !$0.unavailable && !$0.images.isEmpty }
    }

    private var line: String {
        if fresh { return String(localized: "You are friends now") }
        guard let last = model.last(person.id) else {
            return unread ? String(localized: "New activity") : "@\(person.username)"
        }
        if last.isHeart {
            return last.mine
                ? String(localized: "You loved “\(last.text)”")
                : String(localized: "Loved “\(last.text)”")
        }
        return last.mine ? String(localized: "You: \(last.text)") : last.text
    }

    private var ring: Color {
        if fresh { return Ink.leaf }
        return unread ? Ink.violet : .clear
    }

    var body: some View {
        HStack(spacing: Gap.lg) {
            FriendsFace(person: person, ring: ring, open: open, poke: poke)
                .matchedGeometryEffect(id: person.id, in: faces)

            Button(action: open) {
                VStack(alignment: .leading, spacing: Gap.xs) {
                    HStack(spacing: Gap.sm) {
                        PersonName(person: person, model: model)
                        if unread {
                            Circle().fill(Ink.violet).frame(width: 7, height: 7)
                        }
                    }
                    Text(line)
                        .font(.spaceWhisper)
                        .foregroundStyle(fresh ? Ink.leaf : unread ? Ink.paper : Ink.dust)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.97))
            .accessibilityLabel(
                unread
                    ? Text("\(model.spokenName(person)). Unread. \(line)")
                    : Text("\(model.spokenName(person)). \(line)")
            )
            .accessibilityHint("Opens your conversation")
            .accessibilityAction(named: Text("Poke")) { poke() }

            if let latest {
                FriendsPrint(post: latest, model: model)
            }
        }
        .padding(.leading, Gap.md)
        .padding(.trailing, Gap.md)
        .padding(.vertical, Gap.md)
        .background(Ink.raised, in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
        .overlay {
            if unread {
                RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                    .strokeBorder(Ink.violet.edge, lineWidth: 1)
            }
        }
    }

    private func open() {
        ui.openChat(person.id)
    }
}

private struct FriendsFace: View {
    private static let hold = 0.5

    let person: SpacePerson
    let ring: Color
    let open: () -> Void
    let poke: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var holding = false
    @State private var ramp: Task<Void, Never>?
    @State private var pokes = 0

    var body: some View {
        Face(person: person, size: 64, ring: ring)
            .scaleEffect(holding ? (reduceMotion ? 0.95 : 0.84) : 1)
            .background {
                if pokes > 0, !reduceMotion {
                    FriendsRipple().id(pokes)
                }
            }
            .overlay {
                Circle()
                    .trim(from: 0, to: holding ? 1 : 0)
                    .stroke(Ink.violet, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(-Gap.xs)
            }
            .overlay(alignment: .topTrailing) {
                if pokes > 0 {
                    FriendsWave().id(pokes)
                }
            }
            .contentShape(Circle())
            .onTapGesture(perform: open)
            .onLongPressGesture(minimumDuration: Self.hold, maximumDistance: 30) {
                fire()
            } onPressingChanged: { pressing in
                if pressing {
                    begin()
                } else {
                    release()
                }
            }
            .accessibilityHidden(true)
    }

    private func begin() {
        withAnimation(.easeOut(duration: Self.hold)) { holding = true }
        ramp?.cancel()
        ramp = Task {
            let steps: [(Int, CGFloat)] = [(120, 0.4), (140, 0.65), (140, 0.9)]
            for (wait, strength) in steps {
                try? await Task.sleep(for: .milliseconds(wait))
                if Task.isCancelled { return }
                Haptics.soft(strength)
            }
        }
    }

    private func release() {
        ramp?.cancel()
        withAnimation(.pop) { holding = false }
    }

    private func fire() {
        ramp?.cancel()
        pokes += 1
        withAnimation(.pop) { holding = false }
        poke()
    }
}

private struct FriendsRipple: View {
    private static let ripple = Animation.easeOut(duration: 0.7)

    @State private var spread = false

    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { ring in
                Circle()
                    .strokeBorder(Ink.violet.opacity(0.75), lineWidth: 2)
                    .scaleEffect(spread ? 1.8 + CGFloat(ring) * 0.4 : 1)
                    .opacity(spread ? 0 : 0.9)
                    .animation(Self.ripple.delay(Double(ring) * 0.09), value: spread)
            }
        }
        .allowsHitTesting(false)
        .onAppear { spread = true }
    }
}

private struct FriendsWave: View {
    @State private var shown = false
    @State private var gone = false

    var body: some View {
        Text(verbatim: "👋")
            .font(.spaceIcon(.hero))
            .scaleEffect(shown ? 1 : 0.2)
            .rotationEffect(.degrees(shown ? 14 : -24), anchor: .bottomTrailing)
            .opacity(gone ? 0 : 1)
            .offset(x: 14, y: gone ? -34 : -16)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.pop) { shown = true }
                withAnimation(.fade.delay(0.6)) { gone = true }
            }
    }
}

private struct FriendsPrint: View {
    let post: SpacePost
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui

    private var tilt: Double {
        let sum = post.author.id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return sum.isMultiple(of: 2) ? 5 : -4
    }

    var body: some View {
        GeometryReader { geo in
            Button {
                ui.openPost(post.id, in: model, from: geo.frame(in: .global))
            } label: {
                Picture(id: post.images[0])
                    .clipShape(RoundedRectangle(cornerRadius: Corner.xs, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Corner.xs, style: .continuous)
                            .strokeBorder(Ink.glass, lineWidth: 1)
                    }
                    .overlay(alignment: .topTrailing) {
                        if post.isNew {
                            Circle().fill(Ink.accent)
                                .frame(width: 9, height: 9)
                                .overlay { Circle().strokeBorder(Ink.raised, lineWidth: 1.5) }
                                .offset(x: 3, y: -3)
                        }
                    }
            }
            .buttonStyle(.press)
            .accessibilityLabel(
                "Latest photo from \(model.spokenName(post.author)), \(post.spokenAge)"
            )
        }
        .frame(width: 52, height: 66)
        .rotationEffect(.degrees(tilt))
        .shadow(color: Ink.scrim, radius: 8, y: 4)
        .opacity(ui.lift?.postID == post.id ? 0 : 1)
    }
}
