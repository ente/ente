import PhotosUI
import SwiftUI

struct NameField: View {
    @Binding var name: String
    var autofocus = false
    var submit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $name, prompt: Text("Your name").foregroundStyle(Ink.faint))
            .font(.spaceProseLarge)
            .foregroundStyle(Ink.paper)
            .tint(Ink.paper)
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
                .tint(Ink.paper)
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
        .background(Ink.lifted, in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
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
    case empty, checking, free, taken, unknown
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
    let runtime: SpaceRuntime
    @Binding var username: String
    @Binding var state: UsernameState
    var autofocus = false
    var submit: () -> Void = {}
    @State private var checks = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            UsernameInput(username: $username, tint: tint, autofocus: autofocus, submit: submit)
            HStack(spacing: Gap.sm) {
                if state == .checking {
                    ProgressView().controlSize(.mini).tint(Ink.dust)
                } else if let symbol {
                    Image(systemName: symbol).font(.caption.bold())
                }
                Text(status).font(.spaceSmall)
                if state == .unknown {
                    Button("Try again") { checks += 1 }
                        .font(.spaceSmall).foregroundStyle(Ink.paper).frame(minHeight: 44)
                }
            }
            .foregroundStyle(tint)
            .padding(.leading, Gap.xs)
        }
        .task(id: "\(username)#\(checks)") { await check() }
    }

    private func check() async {
        guard !username.isEmpty else { return state = .empty }
        if mine { return state = .free }
        if let problem = validateUsername(username: username) { return state = .problem(problem) }
        state = .checking
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let available = try? await runtime.usernameAvailable(username)
        guard !Task.isCancelled else { return }
        switch available {
        case true?: state = .free
        case false?: state = .taken
        case nil: state = .unknown
        }
        if state == .free { Haptics.tick() } else { Haptics.warning() }
    }

    private var mine: Bool { runtime.hasProfile && username == model.me.username }

    private var tint: Color {
        switch state {
        case .free: mine ? Ink.dust : Ink.leaf
        case .taken, .problem(.reserved): Ink.ember
        default: Ink.dust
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
    let runtime: SpaceRuntime
    let isSetup: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var username: String
    @State private var usernameEdited: Bool
    @State private var usernameState: UsernameState
    @State private var pick: PhotosPickerItem?
    @State private var picked = PickedPicture()
    @State private var removed = false
    @State private var saving = false
    @State private var failure: String?
    @State private var leaving = false

    private let face: CGFloat = 148

    init(model: SpaceModel, runtime: SpaceRuntime, isSetup: Bool) {
        self.model = model
        self.runtime = runtime
        self.isSetup = isSetup
        _name = State(initialValue: isSetup ? "" : model.me.displayName)
        _username = State(initialValue: isSetup ? "" : model.me.username)
        _usernameEdited = State(initialValue: !isSetup)
        _usernameState = State(initialValue: isSetup ? .empty : .free)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var draft: Person {
        Person(
            id: model.me.id, username: username, name: trimmedName.isEmpty ? nil : trimmedName,
            picture: removed || isSetup ? nil : model.me.picture)
    }

    private var changed: Bool {
        isSetup
            || name != model.me.displayName || username != model.me.username
            || picked.picture != nil || removed
    }

    private var ready: Bool {
        changed && !picked.isOpening && usernameState == .free && !trimmedName.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Gap.xl) {
                if isSetup {
                    VStack(alignment: .leading, spacing: Gap.sm) {
                        Text("Set up your Space").font(.spaceHero).foregroundStyle(Ink.paper)
                        Text("Friends see your name and photo. Anyone can look up your username.")
                            .font(.spaceLabel).foregroundStyle(Ink.dust)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Gap.lg)
                } else {
                    HStack {
                        Button("Cancel") { dismiss() }
                            .font(.spaceLabel).foregroundStyle(Ink.dust).frame(minHeight: 44)
                        Spacer()
                        Text("Edit profile").font(.spaceName).foregroundStyle(Ink.paper)
                        Spacer()
                        Button("Save", action: save)
                            .font(.spaceLabel)
                            .foregroundStyle(ready ? Ink.paper : Ink.faint)
                            .frame(minHeight: 44)
                            .disabled(!ready || saving)
                            .overlay { if saving { ProgressView().tint(Ink.paper) } }
                    }
                }

                if let failure {
                    Text(failure).font(.spaceSmall).foregroundStyle(Ink.ember)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: Gap.md) {
                    Group {
                        if let picture = picked.picture {
                            PictureCrop(picture: picture, frame: $picked.frame, diameter: face)
                        } else {
                            Face(person: draft, size: face)
                        }
                    }
                    .overlay { if picked.isOpening { OpeningMark() } }

                    if picked.picture != nil {
                        Text("Drag to move. Pinch to zoom.")
                            .font(.spaceWhisper).foregroundStyle(Ink.dust)
                    } else if picked.isUnreadable {
                        Text("That photo wouldn't open. Try another.")
                            .font(.spaceWhisper).foregroundStyle(Ink.ember)
                    }

                    let hasPicture = picked.picture != nil || !draft.avatar.isEmpty
                    HStack(spacing: Gap.sm) {
                        PhotosPicker(selection: $pick, matching: .images) {
                            Label(
                                hasPicture ? "Change picture" : "Add picture",
                                systemImage: "photo"
                            )
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.paper)
                            .padding(.horizontal, Gap.lg)
                            .frame(height: 44)
                            .background(Ink.lifted, in: Capsule())
                        }
                        .buttonStyle(.press)

                        if picked.picture != nil || !draft.avatar.isEmpty {
                            SpaceButton(title: "Remove", style: .destructive) {
                                Haptics.tap()
                                picked.remove()
                                pick = nil
                                removed = true
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Gap.md) {
                    NameField(name: $name, autofocus: isSetup)
                    UsernameField(
                        model: model, runtime: runtime, username: $username, state: $usernameState)
                }
                .onChange(of: name) { _, updated in
                    if isSetup && !usernameEdited {
                        let folded = updated.folding(options: .diacriticInsensitive, locale: nil)
                        username = String(
                            sanitizeUsername(typed: folded).drop { $0 == "." || $0 == "_" })
                    }
                }
                .onChange(of: username) { _, updated in
                    if isSetup && !updated.isEmpty && updated != suggested(name) {
                        usernameEdited = true
                    }
                }

                if isSetup {
                    SpaceButton(title: "Continue", enabled: ready, loading: saving, action: save)
                    SpaceButton(title: "Log out", style: .quiet) { leaving = true }
                }
            }
            .padding(SpaceMetrics.margin)
            .disabled(saving)
        }
        .scrollDismissesKeyboard(.interactively)
        .background((isSetup ? Ink.canvas : Ink.raised).ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(!isSetup && changed)
        .logOutDialog(isPresented: $leaving) { Task { await runtime.logOut() } }
        .task(id: pick) { if let pick { await picked.open(pick.picture) } }
    }

    private func suggested(_ value: String) -> String {
        let folded = value.folding(options: .diacriticInsensitive, locale: nil)
        return String(sanitizeUsername(typed: folded).drop { $0 == "." || $0 == "_" })
    }

    private func save() {
        let change = picked.change ?? (removed ? .remove : .keep)
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await runtime.saveProfile(
                    name: trimmedName, username: username, picture: change)
                Haptics.success()
                if !isSetup { dismiss() }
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
