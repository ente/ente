import EnteComponents
import SwiftUI

struct WidgetStudio: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @State private var draft: Set<String>?
    @State private var savedFlash = false

    private var chosen: Set<String> { draft ?? model.widgetIDs }
    private var dirty: Bool { chosen != model.widgetIDs }
    private var preview: Post? { model.previewPost(chosen) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.xl) {
                previewCard
                picker
                notes
            }
            .padding(SpaceMetrics.margin)
        }
        .background(Ink.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { saveBar }
        .navigationTitle("Home Screen")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ink.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private var previewCard: some View {
        let shape = RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
        return Button {
            guard let post = preview else { return }
            Haptics.tap()
            ui.jumpToPost(post.id, in: model)
        } label: {
            Group {
                if let post = preview, post.isShowable {
                    FriendPhoto(post: model.widgetCopy(post), isStacked: false) {
                        Picture(id: post.photos[0].picture)
                    } avatar: {
                        Face(person: post.author, size: 26)
                    }
                } else {
                    VStack(spacing: Gap.md) {
                        Image.space.resizable().frame(width: 58, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: Corner.md))
                        Text(chosen.isEmpty ? "Choose friends" : "Nothing new yet")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Ink.onPhoto)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.06, green: 0.2, blue: 0.12), .black],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 196)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Ink.line, lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            VStack(alignment: .leading, spacing: Gap.xs) {
                Text("Who appears").font(.spaceTitle).foregroundStyle(Ink.paper)
                Text("Only confirmed friends. They won't be notified.")
                    .font(.spaceLabel).foregroundStyle(Ink.dust)
            }

            if model.friends.isEmpty {
                Text("Add a friend first to show their photos on your Home Screen.")
                    .font(.spaceWhisper).foregroundStyle(Ink.dust)
            } else {
                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                    spacing: Gap.lg
                ) {
                    ForEach(model.friends) { friend in
                        faceCell(friend.person)
                    }
                }
            }
        }
    }

    private func faceCell(_ person: Person) -> some View {
        let on = chosen.contains(person.id)
        return Button {
            var next = chosen
            if on { next.remove(person.id) } else { next.insert(person.id) }
            savedFlash = false
            Haptics.tick()
            withAnimation(.pop) { draft = next }
        } label: {
            VStack(spacing: Gap.sm) {
                Face(person: person, size: 68, ring: on ? Ink.leaf : Ink.line)
                    .saturation(on ? 1 : 0.3)
                    .overlay(alignment: .bottomTrailing) {
                        if on {
                            Image(systemName: "checkmark")
                                .font(.caption.bold())
                                .foregroundStyle(Ink.canvas)
                                .frame(width: 24, height: 24)
                                .background(Ink.leaf, in: Circle())
                                .overlay { Circle().strokeBorder(Ink.canvas, lineWidth: 2) }
                        }
                    }
                Text(person.displayName)
                    .font(.spaceLabel)
                    .foregroundStyle(on ? Ink.paper : Ink.dust)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.spokenName(person))
        .accessibilityValue(on ? "Chosen" : "Not chosen")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            Text(
                "To add the widget, press and hold the Space icon on your Home Screen and pick a size."
            )
            Text("Anyone who can see your Home Screen can see these photos.")
            Text("After you remove a friend, iOS may keep showing their last photo for a while.")
        }
        .font(.spaceWhisper)
        .foregroundStyle(Ink.dust)
    }

    private var statusLine: LocalizedStringKey {
        if savedFlash { return "Widget selection saved" }
        if dirty {
            return chosen.isEmpty
                ? "No friends, not saved yet." : "\(chosen.count) friends, not saved yet."
        }
        let names = model.friends.map(\.person)
            .filter { model.widgetIDs.contains($0.id) }
            .map { model.plainName($0) }
        return names.isEmpty
            ? "Choose friends to fill this widget."
            : "Selected \(names.formatted(.list(type: .and)))."
    }

    private var saveBar: some View {
        HStack(spacing: Gap.lg) {
            Text(statusLine)
                .font(.spaceSmall)
                .foregroundStyle(savedFlash ? Ink.leaf : Ink.dust)
                .frame(maxWidth: .infinity, alignment: .leading)
            ActionButton(
                String(localized: savedFlash ? "Saved" : "Save"), size: .small, density: .compact
            ) {
                model.saveWidget(chosen)
                draft = nil
                Haptics.success()
                savedFlash = true
                Task {
                    try? await Task.sleep(for: .milliseconds(1800))
                    savedFlash = false
                }
            }
            .disabled(!dirty)
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.vertical, Gap.md)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
    }
}
