import PhotosUI
import SwiftUI

struct PrimaryAction: View {
    let title: LocalizedStringKey
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.spaceName)
                .foregroundStyle(enabled ? Ink.canvas : Ink.faint)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(enabled ? Ink.paper : Ink.lifted, in: Capsule())
        }
        .buttonStyle(.press)
        .disabled(!enabled)
        .animation(.quick, value: enabled)
    }
}

struct SecondaryAction: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.spaceName)
                .foregroundStyle(Ink.paper)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Ink.lifted, in: Capsule())
        }
        .buttonStyle(.press)
    }
}

struct QuietAction: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.spaceLabel)
                .foregroundStyle(Ink.dust)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
    }
}

struct NameField: View {
    @Binding var name: String
    var autofocus = false
    var submit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $name, prompt: Text("Your name").foregroundStyle(Ink.faint))
            .font(.spaceProseLarge)
            .foregroundStyle(Ink.paper)
            .tint(Ink.accent)
            .textContentType(.name)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.next)
            .onSubmit(submit)
            .focused($focused)
            .padding(.horizontal, Gap.lg)
            .frame(minHeight: 56)
            .background(
                Ink.lifted, in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
            )
            .accessibilityLabel("Your name")
            .onAppear { if autofocus { focused = true } }
    }
}

struct UsernameInput: View {
    @Binding var username: String
    var tint = Ink.dust
    var autofocus = false
    var submitLabel = SubmitLabel.next
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Gap.hair) {
            Text(verbatim: "@").font(.spaceProseLarge).foregroundStyle(Ink.dust)
            TextField("", text: $username, prompt: Text("username").foregroundStyle(Ink.faint))
                .font(.spaceProseLarge)
                .foregroundStyle(Ink.paper)
                .tint(Ink.accent)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(submitLabel)
                .onSubmit(submit)
                .focused($focused)
        }
        .padding(.horizontal, Gap.lg)
        .frame(minHeight: 56)
        .background(
            Ink.lifted, in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                .strokeBorder(tint.edge, lineWidth: 1.2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Username")
        .onAppear { if autofocus { focused = true } }
        .onChange(of: username) { _, typed in
            let clean = sanitizeUsername(typed: typed)
            if clean != typed { username = clean }
        }
    }
}

enum UsernameState: Equatable {
    case empty
    case checking
    case free
    case taken
    case unknown
    case problem(UsernameProblem)

    init?(_ error: Error) {
        switch error {
        case SpaceError.UsernameTaken: self = .taken
        case SpaceError.UsernameReserved: self = .problem(.reserved)
        case SpaceError.UsernameInvalid: self = .problem(.characters)
        default: return nil
        }
    }
}

struct UsernameField: View {
    let model: SpaceModel
    let profiles: SpaceRuntime
    @Binding var username: String
    @Binding var state: UsernameState
    var autofocus = false
    var submit: () -> Void = {}
    @State private var checks = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            UsernameInput(
                username: $username, tint: tint, autofocus: autofocus, submit: submit)

            HStack(spacing: Gap.sm) {
                if state == .checking {
                    ProgressView().controlSize(.mini).tint(Ink.dust)
                } else if let symbol {
                    Image(systemName: symbol).font(.spaceIcon(.small, weight: .bold))
                }
                Text(status).font(.spaceSmall)
                if state == .unknown {
                    Button("Try again") { checks += 1 }
                        .font(.spaceSmall)
                        .foregroundStyle(Ink.accent)
                        .frame(minHeight: 44)
                }
            }
            .foregroundStyle(tint)
            .padding(.leading, Gap.xs)
            .frame(minHeight: 20, alignment: .leading)
            .animation(.quick, value: state)
        }
        .task(id: Check(username: username, count: checks)) { await check() }
    }

    private struct Check: Equatable {
        let username: String
        let count: Int
    }

    // The rules are known here, so they answer at once. Whether the name is free is the server's
    // answer, so it waits until typing pauses.
    private func check() async {
        guard !username.isEmpty else {
            state = .empty
            return
        }
        if mine {
            state = .free
            return
        }
        if let problem = validateUsername(username: username) {
            state = .problem(problem)
            return
        }
        state = .checking
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let available = try? await profiles.usernameAvailable(username)
        guard !Task.isCancelled else { return }
        switch available {
        case true?: state = .free
        case false?: state = .taken
        case nil: state = .unknown
        }
        if state == .free { Haptics.tick() } else { Haptics.warning() }
    }

    private var mine: Bool { profiles.hasProfile && username == model.me.username }

    private var tint: Color {
        switch state {
        case .empty, .checking, .unknown: Ink.dust
        case .free: mine ? Ink.dust : Ink.leaf
        case .taken, .problem(.reserved): Ink.ember
        case .problem: Ink.dust
        }
    }

    private var symbol: String? {
        switch state {
        case .free: mine ? nil : "checkmark"
        case .taken, .problem(.reserved): "xmark"
        default: nil
        }
    }

    private var status: LocalizedStringKey {
        switch state {
        case .empty: "Friends add you with this."
        case .checking: "Checking…"
        case .unknown: "Couldn't check."
        case .free: mine ? "Friends add you with this." : "@\(username) is free."
        case .taken: "@\(username) is taken."
        case .problem(.short): "At least 4 characters."
        case .problem(.long): "30 characters at most."
        case .problem(.characters): "Start with a letter or a number."
        case .problem(.reserved): "Usernames can't start with ente."
        }
    }
}

struct ProfileScreen: View {
    let model: SpaceModel
    let profiles: SpaceRuntime
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var username: String
    @State private var usernameState = UsernameState.free
    @State private var pick: PhotosPickerItem?
    @State private var picked = PickedPicture()
    @State private var removed = false
    @State private var saving = false
    @State private var failure: String?

    private let face: CGFloat = 148

    init(model: SpaceModel, profiles: SpaceRuntime) {
        self.model = model
        self.profiles = profiles
        _name = State(initialValue: model.me.name)
        _username = State(initialValue: model.me.username)
    }

    private var draft: SpacePerson {
        SpacePerson(
            id: model.me.id, name: name, username: username,
            avatar: removed ? "" : model.me.avatar)
    }

    private var changed: Bool {
        name != model.me.name || username != model.me.username || picked.picture != nil
            || removed
    }

    private var ready: Bool {
        changed && !picked.isOpening && usernameState == .free
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Gap.xxl) {
                HStack {
                    Button("Cancel") { dismiss() }
                        .font(.spaceLabel)
                        .foregroundStyle(Ink.dust)
                        .frame(minHeight: 44)
                    Spacer()
                    Text("Edit profile").font(.spaceName).foregroundStyle(Ink.paper)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Save", action: save)
                        .font(.spaceLabel)
                        .foregroundStyle(ready ? Ink.accent : Ink.faint)
                        .frame(minHeight: 44)
                        .disabled(!ready)
                        .opacity(saving ? 0 : 1)
                        .overlay { if saving { ProgressView().tint(Ink.accent) } }
                }

                if let failure {
                    Text(failure).font(.spaceSmall).foregroundStyle(Ink.ember)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: Gap.lg) {
                    Group {
                        if let picture = picked.picture {
                            PictureCrop(picture: picture, frame: $picked.frame, diameter: face)
                        } else {
                            Face(person: draft, size: face)
                        }
                    }
                    .overlay { if picked.isOpening { OpeningMark() } }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))

                    if picked.picture != nil {
                        Text("Drag to move. Pinch to zoom.").font(.spaceWhisper)
                            .foregroundStyle(Ink.dust)
                    } else if picked.isUnreadable {
                        Text("That photo wouldn't open. Try another.").font(.spaceWhisper)
                            .foregroundStyle(Ink.ember)
                    }

                    HStack(spacing: Gap.sm) {
                        PhotosPicker(selection: $pick, matching: .images) {
                            Label("Change picture", systemImage: "photo")
                                .font(.spaceLabel)
                                .foregroundStyle(Ink.paper)
                                .padding(.horizontal, Gap.lg)
                                .frame(height: 44)
                                .background(Ink.lifted, in: Capsule())
                        }
                        .buttonStyle(.press)

                        if picked.picture != nil || !draft.avatar.isEmpty {
                            Button {
                                Haptics.tap()
                                withAnimation(.settle) {
                                    picked.remove()
                                    pick = nil
                                    removed = true
                                }
                            } label: {
                                Text("Remove")
                                    .font(.spaceLabel)
                                    .foregroundStyle(Ink.ember)
                                    .padding(.horizontal, Gap.lg)
                                    .frame(height: 44)
                                    .background(Ink.lifted, in: Capsule())
                            }
                            .buttonStyle(.press)
                            .accessibilityLabel("Remove picture")
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Gap.md) {
                    NameField(name: $name)
                    UsernameField(
                        model: model, profiles: profiles, username: $username,
                        state: $usernameState)
                }
            }
            .padding(SpaceMetrics.margin)
            .disabled(saving)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Ink.raised.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(changed)
        .task(id: pick) { if let pick { await picked.open(pick.picture) } }
    }

    private func save() {
        let change = picked.change ?? (removed ? .remove : .keep)
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await profiles.saveProfile(name: name, username: username, picture: change)
                Haptics.success()
                dismiss()
            } catch {
                Haptics.warning()
                if let state = UsernameState(error) {
                    usernameState = state
                } else {
                    failure = SpaceRuntime.message(error)
                }
            }
        }
    }
}
