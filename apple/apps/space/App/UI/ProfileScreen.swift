import EnteComponents
import PhotosUI
import SwiftUI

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
    var submit: () -> Void = {}
    @State private var checks = 0

    var body: some View {
        InputField(
            text: $username,
            placeholder: Strings.usernamePlaceholder,
            message: status,
            state: fieldState,
            leading: { Text(verbatim: "@") }
        )
        .textContentType(.username)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.asciiCapable)
        .submitLabel(.next)
        .onSubmit(submit)
        .onChange(of: username) { _, typed in
            let clean = sanitizeUsername(typed: typed)
            if clean != typed { username = clean }
        }
        .overlay(alignment: .bottomTrailing) {
            if state == .unknown {
                ActionButton(
                    Strings.tryAgain, variant: .link, size: .small, density: .compact
                ) { checks += 1 }
            }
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

    private var fieldState: InputState {
        switch state {
        case .free: mine ? .normal : .success
        case .taken, .problem(.reserved): .error
        default: .normal
        }
    }

    private var status: String {
        switch state {
        case .empty: Strings.friendsAddYouWithThis
        case .checking: Strings.checking
        case .unknown: Strings.couldntCheck
        case .free: mine ? Strings.friendsAddYouWithThis : Strings.usernameFree(username)
        case .taken: Strings.usernameTaken(username)
        case .problem(.short): Strings.usernameTooShort
        case .problem(.long): Strings.usernameTooLong
        case .problem(.characters): Strings.usernameCharacters
        case .problem(.reserved): Strings.usernameReserved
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
        isSetup || name != model.me.displayName || username != model.me.username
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
                        Text(Strings.setUpYourSpace).font(.spaceHero).foregroundStyle(Ink.paper)
                        Text(Strings.setupProfileHint)
                            .font(.spaceLabel).foregroundStyle(Ink.dust)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Gap.lg)
                } else {
                    HStack {
                        Button(Strings.cancel) { dismiss() }
                            .font(.spaceLabel).foregroundStyle(Ink.dust).frame(minHeight: 44)
                        Spacer()
                        Text(Strings.editProfile).font(.spaceName).foregroundStyle(Ink.paper)
                        Spacer()
                        ActionButton(
                            Strings.save, size: .small, density: .compact,
                            loading: saving, action: save
                        )
                        .disabled(!ready || saving)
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
                    .overlay {
                        if picked.isOpening {
                            ProgressView().tint(Ink.onPhoto).padding(Gap.md)
                                .background(Ink.scrim, in: Circle())
                        }
                    }

                    if picked.picture != nil {
                        Text(Strings.cropHint)
                            .font(.spaceWhisper).foregroundStyle(Ink.dust)
                    } else if picked.isUnreadable {
                        Text(Strings.photoUnreadable)
                            .font(.spaceWhisper).foregroundStyle(Ink.ember)
                    }

                    let hasPicture = picked.picture != nil || !draft.avatar.isEmpty
                    HStack(spacing: Gap.sm) {
                        PhotosPicker(selection: $pick, matching: .images) {
                            Label(
                                hasPicture ? Strings.changePicture : Strings.addPicture,
                                systemImage: "photo"
                            )
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.paper)
                            .padding(.horizontal, Gap.lg)
                            .frame(height: 44)
                            .background(Ink.lifted, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        if hasPicture {
                            ActionButton(
                                Strings.remove, variant: .criticalText, size: .small,
                                density: .compact
                            ) {
                                Haptics.tap()
                                picked.remove()
                                pick = nil
                                removed = true
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Gap.md) {
                    InputField(text: $name, placeholder: Strings.yourName)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                    UsernameField(
                        model: model, runtime: runtime, username: $username, state: $usernameState)
                }
                .onChange(of: name) { _, updated in
                    if isSetup && !usernameEdited { username = suggested(updated) }
                }
                .onChange(of: username) { _, updated in
                    if isSetup && !updated.isEmpty && updated != suggested(name) {
                        usernameEdited = true
                    }
                }

                if isSetup {
                    ActionButton(Strings.continueLabel, loading: saving, action: save)
                        .disabled(!ready)
                    ActionButton(
                        Strings.logOut, variant: .link, size: .small,
                        density: .compact
                    ) { leaving = true }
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
