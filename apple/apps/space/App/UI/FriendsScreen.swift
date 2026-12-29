import EnteComponents
import SwiftUI

struct FriendsScreen: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @State private var joined: [String] = []
    @State private var fresh: String?

    private var people: [Friend] {
        func rank(_ friend: Friend) -> Int {
            joined.firstIndex(of: friend.id) ?? (friend.unread ? joined.count : joined.count + 1)
        }
        return model.friends.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.md) {
                header

                ForEach(model.requests) { request in
                    requestCard(request)
                }

                if people.isEmpty {
                    empty
                } else {
                    ForEach(people) { friend in
                        friendRow(friend)
                    }
                }

                if !model.sent.isEmpty {
                    Text("Waiting")
                        .font(.spaceTitle)
                        .foregroundStyle(Ink.paper)
                        .padding(.top, Gap.md)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(model.sent) { request in
                        sentRow(request)
                    }
                }

                homeScreenCard

                if !people.isEmpty {
                    Text("Hold a face to poke")
                        .font(.spaceWhisper)
                        .foregroundStyle(Ink.dust)
                        .frame(maxWidth: .infinity)
                        .padding(.top, Gap.sm)
                }
            }
            .padding(.horizontal, SpaceMetrics.margin)
            .padding(.top, Gap.sm)
            .padding(.bottom, SpaceMetrics.barClearance + Gap.md)
        }
        .scrollIndicators(.hidden)
        .refreshable { await model.pullToRefresh() }
    }

    private var summary: String {
        guard !people.isEmpty else { return String(localized: "Your people gather here") }
        let unread = model.unreadCount
        return unread == 0
            ? String(localized: "\(people.count) friends")
            : String(localized: "\(people.count) friends. \(unread) have something new.")
    }

    private var header: some View {
        HStack(spacing: Gap.md) {
            VStack(alignment: .leading, spacing: Gap.xs) {
                Text("Friends").font(.spaceHero).foregroundStyle(Ink.paper)
                Text(summary).font(.spaceWhisper).foregroundStyle(Ink.dust)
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
            .buttonStyle(.plain)
            .accessibilityLabel("Add a friend")
        }
        .padding(.bottom, Gap.sm)
    }

    private func requestCard(_ request: FriendRequest) -> some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            Text("Wants to be friends")
                .font(.spaceTiny).textCase(.uppercase).foregroundStyle(Ink.dust)
            HStack(spacing: Gap.lg) {
                Face(person: request.person, size: 52)
                VStack(alignment: .leading, spacing: Gap.hair) {
                    Text(verbatim: "@\(request.person.username)").font(.spaceName).foregroundStyle(
                        Ink.paper)
                    Text("You'll see their name and photos once you accept.")
                        .font(.spaceSmall).foregroundStyle(Ink.dust)
                }
            }
            HStack(spacing: Gap.md) {
                ActionButton(String(localized: "Not now"), variant: .secondary) {
                    withAnimation(.settle) { _ = model.decline(request.id) }
                }
                ActionButton(String(localized: "Accept")) {
                    let person = request.person
                    Haptics.success()
                    withAnimation(.lively) {
                        joined.insert(person.id, at: 0)
                        fresh = person.id
                        _ = model.accept(request.id)
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(2.6))
                        if fresh == person.id { withAnimation(.settle) { fresh = nil } }
                    }
                }
            }
        }
        .padding(Gap.lg)
        .background(Ink.lifted, in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
    }

    private func sentRow(_ request: FriendRequest) -> some View {
        HStack(spacing: Gap.lg) {
            Face(person: request.person, size: 44)
            Text(verbatim: "@\(request.person.username)")
                .font(.spaceName).foregroundStyle(Ink.paper).lineLimit(1)
            Spacer(minLength: 0)
            ActionButton(
                String(localized: "Cancel"), variant: .secondary, size: .small, density: .compact
            ) {
                Haptics.tap()
                withAnimation(.settle) { _ = model.cancel(request.id) }
            }
        }
        .padding(Gap.md)
        .background(Ink.raised, in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
    }

    private func friendRow(_ friend: Friend) -> some View {
        let person = friend.person
        let isFresh = fresh == friend.id
        let latest = model.posts.first { $0.author.id == friend.id && $0.isShowable }
        let ring: Color = isFresh ? Ink.leaf : (friend.unread ? Ink.violet : .clear)
        return HStack(spacing: Gap.md) {
            Face(person: person, size: 56, ring: ring)
                .onTapGesture { ui.openChat(friend.id) }
                .onLongPressGesture { poke(person) }
                .accessibilityHidden(true)

            Button {
                ui.openChat(friend.id)
            } label: {
                VStack(alignment: .leading, spacing: Gap.xs) {
                    HStack(spacing: Gap.sm) {
                        PersonName(person: person, model: model)
                        if friend.unread { Circle().fill(Ink.violet).frame(width: 7, height: 7) }
                    }
                    Text(line(for: friend, isFresh: isFresh))
                        .font(.spaceWhisper)
                        .foregroundStyle(isFresh ? Ink.leaf : friend.unread ? Ink.paper : Ink.dust)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAction(named: Text("Poke")) { poke(person) }

            if let latest {
                Button {
                    ui.openPost(latest.id, in: model)
                } label: {
                    Picture(id: latest.photos[0].picture)
                        .frame(width: 48, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: Corner.xs, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if latest.fresh {
                                Circle().fill(Ink.paper)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 2, y: -2)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "Latest photo from \(model.spokenName(person)), \(latest.spokenAge)")
            }
        }
        .padding(Gap.md)
        .background(Ink.raised, in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
        .overlay {
            if friend.unread {
                RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                    .strokeBorder(Ink.violet.edge, lineWidth: 1)
            }
        }
    }

    private func line(for friend: Friend, isFresh: Bool) -> String {
        if isFresh { return String(localized: "You are friends now") }
        guard let last = friend.last, let text = last.text else {
            return friend.unread ? String(localized: "New activity") : "@\(friend.person.username)"
        }
        if last.heart {
            return last.mine
                ? String(localized: "You loved \"\(text)\"")
                : String(localized: "Loved \"\(text)\"")
        }
        return last.mine ? String(localized: "You: \(text)") : text
    }

    private var empty: some View {
        VStack(spacing: Gap.md) {
            Text("No friends here yet").font(.spaceTitle).foregroundStyle(Ink.paper)
            Text("Space is for people you know. When one of them asks, they show up here.")
                .font(.spaceProse).foregroundStyle(Ink.dust).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Gap.xxl)
    }

    private var homeScreenCard: some View {
        let chosen = model.friends.map(\.person).filter { model.widgetIDs.contains($0.id) }
        return Button {
            Haptics.tap()
            ui.openWidgetStudio()
        } label: {
            HStack(spacing: Gap.lg) {
                if chosen.isEmpty {
                    Image(systemName: "square.grid.2x2.fill")
                        .foregroundStyle(Ink.leaf)
                        .frame(width: 40, height: 40)
                        .background(Ink.lifted, in: Circle())
                } else {
                    HStack(spacing: -Gap.md) {
                        ForEach(chosen.prefix(4)) { person in
                            Face(person: person, size: 34)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: Gap.hair) {
                    Text("On your Home Screen").font(.spaceName).foregroundStyle(Ink.paper)
                    Text(
                        chosen.isEmpty
                            ? String(localized: "Nobody yet. Choose friends.")
                            : chosen.map { model.plainName($0) }.formatted(.list(type: .and))
                    )
                    .font(.spaceSmall).foregroundStyle(Ink.dust).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Ink.dust)
            }
            .padding(Gap.lg)
            .overlay {
                RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                    .strokeBorder(Ink.line, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .padding(.top, Gap.md)
    }

    private func poke(_ person: Person) {
        Haptics.thud()
        model.poke(person.id)
        ui.sayPoked(person, in: model)
    }
}
