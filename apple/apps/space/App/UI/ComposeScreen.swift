import EnteComponents
import PhotosUI
import SwiftUI

struct PostDraft {
    var photos: [String] = [] { didSet { if photos != oldValue { request = UUID().uuidString } } }
    var clips: [String: ClipEdit] = [:] {
        didSet { if clips != oldValue { request = UUID().uuidString } }
    }
    var caption = "" { didSet { if caption != oldValue { request = UUID().uuidString } } }
    private(set) var request = UUID().uuidString
}

struct ComposeScreen: View {
    private struct Editing: Identifiable {
        let id = UUID()
        let source: ClipSource
        let edit: ClipEdit
        let answer: CheckedContinuation<ClipEdit?, Never>
    }

    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = PostDraft()
    @State private var picks: [PhotosPickerItem] = []
    @State private var uploads: [String: NewPhoto] = [:]
    @State private var clips: [String: ComposeClip] = [:]
    @State private var editing: Editing?
    @State private var asked: Editing?
    @State private var edited: ClipEdit?
    @State private var opening = false
    @State private var loading: Task<Void, Never>?
    @State private var posting = false
    @State private var problem: LocalizedStringKey?
    @State private var front = 0
    @State private var asksDiscard = false
    @FocusState private var writing: Bool

    private static let limit = Int(SpaceModel.limits.maxPostPhotos)
    private var chosen: [String] { draft.photos }

    private var dirty: Bool {
        !chosen.isEmpty || !draft.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canPost: Bool {
        !chosen.isEmpty && !opening && !posting && clips.values.allSatisfy { $0.upload != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: Gap.lg) {
                    preview
                    orderRow
                    captionRow
                    tray
                }
                .padding(.bottom, Gap.lg)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .allowsHitTesting(!posting)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { problemLine }
        .background(Ink.raised.ignoresSafeArea())
        .presentationBackground(Ink.raised)
        .presentationCornerRadius(Corner.xl)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(dirty || posting)
        .onChange(of: picks) { if !opening { open() } }
        .onChange(of: scenePhase) {
            if scenePhase == .active { for clip in clips.values { clip.prepareAgain() } }
        }
        .onChange(of: firstFailed) { _, index in
            if let index { withAnimation(.lively) { front = index } }
        }
        .onDisappear {
            loading?.cancel()
            model.pictures.release(uploads.keys)
            for clip in clips.values { clip.discard() }
            finishEditing()
        }
        .sheet(item: $editing, onDismiss: finishEditing) { item in
            ClipEditor(source: item.source, edit: item.edit) {
                edited = $0
                editing = nil
            }
        }
        .confirmationDialog(
            "Discard this post?", isPresented: $asksDiscard, titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive) { ui.composing = false }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("What you picked and your words will be gone.")
        }
    }

    private var firstFailed: Int? {
        chosen.firstIndex {
            if case .failed = clips[$0]?.state { true } else { false }
        }
    }

    private var header: some View {
        HStack {
            Button {
                if dirty { asksDiscard = true } else { ui.composing = false }
            } label: {
                GlassIcon(symbol: "xmark")
            }
            .buttonStyle(.plain)
            .disabled(posting)
            .accessibilityLabel("Close")

            Spacer()
            Text("New post").font(.spaceName).foregroundStyle(Ink.paper)
                .accessibilityAddTraits(.isHeader)
            Spacer()

            ActionButton(
                String(localized: posting ? "Posting" : "Post"), size: .small, density: .compact,
                loading: posting, action: post
            )
            .disabled(!canPost)
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.xl)
        .padding(.bottom, Gap.sm)
    }

    @ViewBuilder private var preview: some View {
        if chosen.isEmpty {
            RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.5, dash: [7, 7]))
                .frame(height: 220)
                .overlay {
                    VStack(spacing: Gap.md) {
                        Image(systemName: "photo.on.rectangle.angled").font(.largeTitle)
                        Text("Pick a photo or a video below").font(.spaceWhisper)
                    }
                    .foregroundStyle(Ink.dust)
                }
                .padding(.horizontal, SpaceMetrics.margin)
        } else {
            VStack(spacing: Gap.sm) {
                TabView(selection: $front) {
                    ForEach(Array(chosen.enumerated()), id: \.element) { index, key in
                        let clip = clips[key]
                        let picture = clip?.picture ?? key
                        Picture(id: picture)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay { if let clip { ClipOverlay(clip: clip) { editAgain(key) } } }
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    remove(key)
                                } label: {
                                    GlassIcon(symbol: "xmark", size: 34)
                                        .padding(Gap.sm)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove item \(index + 1)")
                            }
                            .clipShape(
                                RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { if clip != nil { editAgain(key) } }
                            .padding(.horizontal, SpaceMetrics.margin)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 240)

                if chosen.count > 1 {
                    CarouselDots(count: chosen.count, index: min(front, chosen.count - 1))
                }
            }
        }
    }

    private var orderRow: some View {
        HStack(spacing: Gap.sm) {
            if chosen.count > 1 {
                mover("arrow.left", "Move earlier", by: -1)
                Text("\(min(front, chosen.count - 1) + 1) of \(chosen.count)")
                    .font(.spaceLabel)
                    .foregroundStyle(Ink.dust)
                    .frame(maxWidth: .infinity)
                mover("arrow.right", "Move later", by: 1)
            } else {
                Text(
                    chosen.isEmpty
                        ? "Pick up to \(Self.limit) photos and videos."
                        : "Add another and it becomes a carousel."
                )
                .font(.spaceWhisper)
                .foregroundStyle(Ink.dust)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, SpaceMetrics.margin)
    }

    private func mover(_ symbol: String, _ label: LocalizedStringKey, by delta: Int) -> some View {
        let target = front + delta
        let possible = chosen.indices.contains(target)
        return Button {
            Haptics.tick()
            withAnimation(.lively) {
                draft.photos.swapAt(front, target)
                front = target
            }
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(possible ? Ink.paper : Ink.faint)
                .frame(width: 44, height: 44)
                .background(Ink.lifted, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!possible)
        .accessibilityLabel(label)
    }

    private var captionRow: some View {
        HStack(alignment: .top, spacing: Gap.md) {
            Face(person: model.me, size: 34)
            TextField(
                "", text: $draft.caption,
                prompt: Text("Say something, or don't").foregroundStyle(Ink.dust),
                axis: .vertical
            )
            .lineLimit(1...5)
            .font(.spaceProseLarge)
            .foregroundStyle(Ink.paper)
            .limited($draft.caption)
            .focused($writing)
            .padding(.top, Gap.xs)
            .accessibilityLabel("Caption")
        }
        .padding(.horizontal, SpaceMetrics.margin)
    }

    private var tray: some View {
        let isOpening = opening
        let isEmpty = chosen.isEmpty
        return HStack {
            PhotosPicker(
                selection: $picks, maxSelectionCount: Self.limit, selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos]), preferredItemEncoding: .current,
                photoLibrary: .shared()
            ) {
                HStack(spacing: Gap.sm) {
                    if isOpening {
                        ProgressView().controlSize(.small).tint(Ink.paper)
                    } else {
                        Image(systemName: "photo.on.rectangle.angled")
                    }
                    Text(isEmpty ? "Choose photos or videos" : "Add more")
                }
                .font(.spaceLabel)
                .foregroundStyle(Ink.paper)
                .padding(.horizontal, Gap.lg)
                .frame(height: 44)
                .background(Ink.lifted, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(opening)

            Spacer()
            Text("\(chosen.count) of \(Self.limit)")
                .font(.spaceSmall)
                .monospacedDigit()
                .foregroundStyle(Ink.dust)
        }
        .padding(.horizontal, SpaceMetrics.margin)
    }

    @ViewBuilder private var problemLine: some View {
        if let problem {
            Text(problem)
                .font(.spaceSmall)
                .foregroundStyle(Ink.ember)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Gap.lg).padding(.vertical, Gap.sm)
                .background(
                    Ink.raised, in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous)
                )
                .padding(.horizontal, SpaceMetrics.margin)
                .padding(.vertical, Gap.sm)
        }
    }

    private func remove(_ key: String) {
        guard let index = chosen.firstIndex(of: key) else { return }
        Haptics.tick()
        withAnimation(.lively) {
            draft.photos.remove(at: index)
            if front >= chosen.count { front = max(chosen.count - 1, 0) }
        }
        picks.removeAll { $0.itemIdentifier == key }
        clips.removeValue(forKey: key)?.discard()
        draft.clips[key] = nil
    }

    private func post() {
        guard canPost else { return }
        Haptics.tap()
        writing = false
        problem = nil
        posting = true
        Task {
            do {
                let id = try await model.publish(
                    chosen.compactMap { clips[$0]?.upload ?? uploads[$0] }, draft.caption,
                    request: draft.request)
                ui.droppedPostID = id
                ui.tab = .home
                ui.composing = false
            } catch {
                posting = false
                Haptics.warning()
                problem =
                    if case SpaceError.PostLimit = error {
                        "You've reached the 250-post limit. Delete a post to share another."
                    } else { "Couldn't post. Your photos are still here." }
            }
        }
    }

    private func open() {
        let ids = picks.compactMap(\.itemIdentifier)
        for id in chosen where !ids.contains(id) { remove(id) }
        let added = picks.filter { pick in !chosen.contains { $0 == pick.itemIdentifier } }
        guard !added.isEmpty else { return }
        opening = true
        problem = nil
        loading = Task {
            for pick in added {
                guard let id = pick.itemIdentifier else { continue }
                if pick.isVideo {
                    if !(await addClip(pick, as: id)) {
                        picks.removeAll { $0.itemIdentifier == id }
                    }
                } else if let upload = await pick.upload() {
                    guard !Task.isCancelled else { return }
                    uploads[id] = upload
                    model.pictures.hold(upload, as: id)
                    withAnimation(.lively) {
                        draft.photos.append(id)
                        front = chosen.count - 1
                    }
                } else {
                    problem = "That photo wouldn't open. Try another."
                    picks.removeAll { $0.itemIdentifier == id }
                }
            }
            opening = false
        }
    }

    private func addClip(_ pick: PhotosPickerItem, as id: String) async -> Bool {
        let file = try? await pick.loadTransferable(type: PickedVideo.self)?.file
        guard let file, let source = try? await ClipSource(file) else {
            if let file { try? FileManager.default.removeItem(at: file) }
            problem = "That video wouldn't open. Try another."
            return false
        }
        guard !Task.isCancelled, let edit = await ask(source, ClipEdit(duration: source.duration))
        else {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        let clip = ComposeClip(source, edit, pictures: model.pictures)
        do { try await clip.use(edit) } catch {
            clip.discard()
            problem = "That video wouldn't open. Try another."
            return false
        }
        guard !Task.isCancelled else {
            clip.discard()
            return false
        }
        clips[id] = clip
        draft.clips[id] = edit
        withAnimation(.lively) {
            draft.photos.append(id)
            front = chosen.count - 1
        }
        return true
    }

    private func editAgain(_ id: String) {
        guard !opening, asked == nil, let clip = clips[id] else { return }
        Haptics.tap()
        writing = false
        Task {
            guard let edit = await ask(clip.source, clip.edit), edit != clip.edit else { return }
            problem = nil
            do {
                try await clip.use(edit)
                draft.clips[id] = edit
            } catch { problem = "That video wouldn't open. Try another." }
        }
    }

    private func ask(_ source: ClipSource, _ edit: ClipEdit) async -> ClipEdit? {
        await withCheckedContinuation { answer in
            let question = Editing(source: source, edit: edit, answer: answer)
            asked = question
            editing = question
        }
    }

    private func finishEditing() {
        asked?.answer.resume(returning: edited)
        asked = nil
        edited = nil
    }
}

private struct ClipOverlay: View {
    let clip: ComposeClip
    let edit: () -> Void

    var body: some View {
        ZStack {
            switch clip.state {
            case .preparing:
                ProgressView(value: max(clip.progress, 0.02))
                    .progressViewStyle(.circular)
                    .tint(Ink.paper)
                    .padding(Gap.md)
                    .background(Ink.scrim, in: Circle())
            case .ready:
                EmptyView()
            case .failed(let error):
                VStack(spacing: Gap.xs) {
                    Text(
                        error == .tooLarge
                            ? "This video is too large. Try a shorter trim."
                            : "Couldn't prepare the video."
                    )
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.onPhoto)
                    .multilineTextAlignment(.center)
                    if error == .failed {
                        ActionButton(
                            String(localized: "Try again"), variant: .link, size: .small,
                            density: .compact
                        ) { clip.prepare() }
                    }
                }
                .padding(Gap.md)
                .background(
                    Ink.shade, in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            Label(ClipLength.clock(clip.edit.length), systemImage: "play.fill")
                .font(.spaceTiny)
                .monospacedDigit()
                .foregroundStyle(Ink.onPhoto)
                .padding(.horizontal, Gap.sm).padding(.vertical, Gap.xs)
                .background(Ink.scrim, in: Capsule())
                .padding(Gap.md)
                .onTapGesture(perform: edit)
        }
    }
}

private struct PickedVideo: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = try SpaceVideos.newFile(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(file: copy)
        }
    }
}

extension PhotosPickerItem {
    // Live Photos expose both image and movie types.
    fileprivate var isVideo: Bool {
        supportedContentTypes.contains { $0.conforms(to: .movie) }
            && !supportedContentTypes.contains { $0.conforms(to: .image) }
    }

    fileprivate func upload() async -> NewPhoto? {
        guard let data = try? await loadTransferable(type: Data.self) else { return nil }
        return await SpacePictures.jpeg(data, edge: 1920)
    }
}
