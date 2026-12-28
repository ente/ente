import PhotosUI
import SwiftUI

struct ProfileSetup: View {
    let model: SpaceModel
    let profiles: SpaceRuntime
    var back: (() -> Void)?

    private enum Step: Int, CaseIterable {
        case name = 1
        case username
        case picture
    }

    @State private var step = Step.name
    @State private var forward = true
    @State private var name = ""
    @State private var username = ""
    @State private var usernameState = UsernameState.empty
    @State private var pick: PhotosPickerItem?
    @State private var picked = PickedPicture()
    @State private var saving = false
    @State private var failure: String?
    @State private var leaving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            header.disabled(saving)

            Group {
                switch step {
                case .name: namePage
                case .username: usernamePage
                case .picture: picturePage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading),
                        removal: .move(edge: forward ? .leading : .trailing)
                    ).combined(with: .opacity))
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.bottom, Gap.md)
        .background(Ink.canvas.ignoresSafeArea())
        .transition(.move(edge: .trailing).combined(with: .opacity))
        .logOutDialog(isPresented: $leaving) { Task { await profiles.logOut() } }
        .task(id: pick) { if let pick { await picked.open(pick.picture) } }
    }

    private func go(_ next: Step) {
        Haptics.tap()
        failure = nil
        forward = next.rawValue > step.rawValue
        // The page that leaves keeps the transition it last rendered with, so the direction has
        // to land one update before the step changes.
        Task { withAnimation(.settle) { step = next } }
    }

    private var header: some View {
        ZStack {
            HStack(spacing: Gap.xs) {
                ForEach(Step.allCases, id: \.self) { dot in
                    Capsule()
                        .fill(dot.rawValue <= step.rawValue ? Ink.paper : Ink.lifted)
                        .frame(width: dot == step ? 24 : 8, height: 8)
                }
            }
            .animation(.lively, value: step)
            .accessibilityElement()
            .accessibilityLabel("Step \(step.rawValue) of \(Step.allCases.count)")

            HStack {
                if let goBack {
                    Button(action: goBack) { GlassIcon(symbol: "chevron.left") }
                        .buttonStyle(.press)
                        .accessibilityLabel("Back")
                }
                Spacer()
                if goBack == nil { QuietAction(title: "Log out") { leaving = true } }
            }
        }
        .frame(minHeight: 44)
        .padding(.top, Gap.sm)
    }

    private var goBack: (() -> Void)? {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return back }
        return { go(previous) }
    }

    private var namePage: some View {
        page(
            title: "What do friends call you?",
            note: "Only your friends see your name. It is encrypted before it leaves your phone."
        ) {
            NameField(name: $name, autofocus: true) {
                if !trimmedName.isEmpty { toUsername() }
            }
        } action: {
            PrimaryAction(title: "Next", enabled: !trimmedName.isEmpty, action: toUsername)
        }
    }

    private func toUsername() {
        if username.isEmpty { username = Self.suggestUsername(from: trimmedName) }
        go(.username)
    }

    private static func suggestUsername(from name: String) -> String {
        let folded = name.folding(options: .diacriticInsensitive, locale: nil)
        let clean = sanitizeUsername(typed: folded)
        return String(clean.drop { $0 == "." || $0 == "_" })
    }

    private var usernamePage: some View {
        page(
            title: "Pick a username",
            note: "This one is public. It is how a friend finds you."
        ) {
            UsernameField(
                model: model, profiles: profiles, username: $username, state: $usernameState,
                autofocus: true
            ) {
                if usernameState == .free { go(.picture) }
            }
        } action: {
            PrimaryAction(title: "Next", enabled: usernameState == .free) { go(.picture) }
        }
    }

    private var picturePage: some View {
        let face: CGFloat = 220
        let blank = SpacePerson(
            id: model.me.id, name: trimmedName, username: username, avatar: "")
        return page(
            title: "Add a face",
            note: "So friends know it's you. You can change it later."
        ) {
            VStack(spacing: Gap.lg) {
                Group {
                    if let picture = picked.picture {
                        PictureCrop(picture: picture, frame: $picked.frame, diameter: face)
                    } else {
                        PhotosPicker(selection: $pick, matching: .images) {
                            Face(person: blank, size: face)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "plus")
                                        .font(.spaceIcon(.large, weight: .heavy))
                                        .foregroundStyle(Ink.canvas)
                                        .frame(width: 56, height: 56)
                                        .background(Ink.paper, in: Circle())
                                        .overlay { Circle().strokeBorder(Ink.canvas, lineWidth: 4) }
                                }
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel("Choose a picture")
                    }
                }
                .transition(.scale(scale: 0.9).combined(with: .opacity))
                .overlay { if picked.isOpening { OpeningMark() } }
                .frame(maxWidth: .infinity)

                if picked.picture != nil {
                    Text("Drag to move. Pinch to zoom.").font(.spaceWhisper)
                        .foregroundStyle(Ink.dust)
                    PhotosPicker(selection: $pick, matching: .images) {
                        Text("Choose another")
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.paper)
                            .padding(.horizontal, Gap.lg)
                            .frame(height: 44)
                            .background(Ink.lifted, in: Capsule())
                    }
                    .buttonStyle(.press)
                } else if picked.isUnreadable {
                    Text("That photo wouldn't open. Try another.").font(.spaceWhisper)
                        .foregroundStyle(Ink.ember)
                }
            }
            .padding(.top, Gap.lg)
        } action: {
            VStack(spacing: Gap.xs) {
                if saving {
                    ProgressView().tint(Ink.paper)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .accessibilityLabel("Setting things up")
                } else if let failure {
                    Text(failure).font(.spaceSmall).foregroundStyle(Ink.ember)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, Gap.sm)
                    PrimaryAction(title: "Try again", action: finish)
                } else if picked.picture == nil {
                    PhotosPicker(selection: $pick, matching: .images) {
                        Text("Add picture")
                            .font(.spaceName)
                            .foregroundStyle(Ink.canvas)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Ink.paper, in: Capsule())
                    }
                    .buttonStyle(.press)
                    QuietAction(title: "Skip for now", action: finish)
                } else {
                    PrimaryAction(title: "Looks good", action: finish)
                }
            }
            .disabled(picked.isOpening)
        }
    }

    private func page(
        title: LocalizedStringKey, note: LocalizedStringKey,
        @ViewBuilder content: () -> some View, @ViewBuilder action: () -> some View
    ) -> some View {
        VStack(spacing: Gap.xl) {
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.xl) {
                    VStack(alignment: .leading, spacing: Gap.sm) {
                        Text(title).font(.spaceHero).foregroundStyle(Ink.paper)
                            .accessibilityAddTraits(.isHeader)
                        Text(note).font(.spaceLabel).foregroundStyle(Ink.dust)
                    }
                    .padding(.top, Gap.xl)
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            action()
        }
    }

    private func finish() {
        let change = picked.change ?? .keep
        saving = true
        Task {
            defer { saving = false }
            do {
                try await profiles.saveProfile(name: name, username: username, picture: change)
                Haptics.success()
            } catch {
                Haptics.warning()
                if UsernameState(error) != nil {
                    go(.username)
                } else {
                    failure = SpaceRuntime.message(error)
                }
            }
        }
    }
}
