import PhotosUI
import SwiftUI

// The server keeps one post for each request, so sending an unchanged draft again is safe.
struct PostDraft {
    var photos: [String] = [] { didSet { if photos != oldValue { renew() } } }
    var clips: [String: ClipEdit] = [:] { didSet { if clips != oldValue { renew() } } }
    var caption = "" { didSet { if caption != oldValue { renew() } } }
    private(set) var request = UUID().uuidString

    private mutating func renew() { request = UUID().uuidString }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = PostDraft()
    @State private var picks: [PhotosPickerItem] = []
    @State private var uploads: [String: SpaceUpload] = [:]
    @State private var clips: [String: ComposeClip]
    @State private var editing: Editing?
    @State private var asked: Editing?
    @State private var edited: ClipEdit?
    @State private var opening = false
    @State private var loading: Task<Void, Never>?
    @State private var posting = false
    @State private var problem: LocalizedStringKey?
    @State private var front = 0
    @State private var sending = false
    @State private var asksDiscard = false
    @State private var refusals = 0
    @State private var refused = false
    @State private var nudge: CGFloat = 0
    @FocusState private var writing: Bool

    private static let limit = Int(SpaceModel.limits.maxPostPhotos)

    init(model: SpaceModel, clips: [String: ComposeClip] = [:]) {
        self.model = model
        _clips = State(initialValue: clips)
    }

    private var chosen: [String] { draft.photos }

    private var dirty: Bool {
        !chosen.isEmpty || !draft.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var tiles: [ComposeTile] {
        chosen.map { ComposeTile(id: $0, picture: clips[$0]?.picture ?? $0, clip: clips[$0]) }
    }

    private var firstFailed: Int? {
        chosen.firstIndex { id in
            if case .failed = clips[id]?.state { true } else { false }
        }
    }

    private var canPost: Bool {
        !chosen.isEmpty && !sending && !opening && !posting
            && clips.values.allSatisfy { $0.upload != nil }
    }

    private func ordinal(_ index: Int) -> String {
        NumberFormatter.localizedString(from: index + 1 as NSNumber, number: .ordinal)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    ComposePile(
                        tiles: tiles, pictures: model.pictures, front: $front,
                        remove: { toggle($0) }, edit: { editAgain($0) }
                    )
                    .scaleEffect(sending ? 0.4 : 1, anchor: .top)
                    .offset(y: sending ? -170 : 0)
                    .opacity(sending ? 0 : 1)
                    captionRow
                    orderRow
                    tray
                }
                .padding(.bottom, Gap.md)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .allowsHitTesting(!sending && !posting)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { problemLine }
        .animation(.settle, value: problem)
        .background(Ink.raised.ignoresSafeArea())
        .presentationBackground(Ink.raised)
        .presentationCornerRadius(Corner.xl)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(dirty || posting)
        .onChange(of: picks) { if !opening { open() } }
        .onChange(of: scenePhase) {
            if scenePhase == .active { for clip in clips.values { clip.prepareAgain() } }
        }
        // It holds up the post, so it has to be where its reason can be read.
        .onChange(of: firstFailed) {
            if let firstFailed { withAnimation(.lively) { front = firstFailed } }
        }
        .onDisappear {
            loading?.cancel()
            model.pictures.release(uploads.keys)
            for clip in clips.values { clip.discard() }
            finishEditing()
        }
        .sheet(item: $editing, onDismiss: finishEditing) { editing in
            ClipEditor(source: editing.source, edit: editing.edit) {
                edited = $0
                self.editing = nil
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
        .task(id: refusals) {
            guard refusals > 0 else { return }
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { withAnimation(.settle) { refused = false } }
        }
    }

    private var header: some View {
        ZStack {
            Button(action: close) { GlassIcon(symbol: "xmark") }
                .buttonStyle(.press)
                .disabled(posting)
                .opacity(posting ? 0.4 : 1)
                .accessibilityLabel("Close")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("New post")
                .font(.spaceName)
                .foregroundStyle(Ink.paper)
                .accessibilityAddTraits(.isHeader)
            postButton
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        // Any larger and "Posting" runs into the title.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.xl)
        .padding(.bottom, Gap.sm)
    }

    private var postButton: some View {
        Button(action: post) {
            HStack(spacing: Gap.xs) {
                Text(posting ? "Posting" : "Post")
                if posting {
                    ProgressView().controlSize(.small).tint(Ink.dust)
                } else {
                    Image(systemName: "arrow.up").font(.spaceIcon(.small, weight: .heavy))
                }
            }
            .font(.spaceName)
            .foregroundStyle(canPost ? Ink.onAccent : Ink.faint)
            .padding(.horizontal, Gap.lg)
            .frame(height: 44)
            .background(canPost ? Ink.accent : Ink.lifted, in: Capsule())
        }
        .buttonStyle(.press)
        .disabled(!canPost)
        .animation(.settle, value: canPost)
        .accessibilityLabel(posting ? "Posting" : "Post")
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
            .tint(Ink.accent)
            .limited($draft.caption)
            .focused($writing)
            .padding(.top, Gap.xs)
            .accessibilityLabel("Caption")
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.md)
        .padding(.bottom, Gap.md)
        .contentShape(Rectangle())
        .onTapGesture { writing = true }
    }

    private var orderRow: some View {
        ZStack {
            if chosen.count > 1 {
                HStack(spacing: Gap.sm) {
                    mover("arrow.left", "Move this one earlier", by: -1)
                    strip
                    mover("arrow.right", "Move this one later", by: 1)
                }
                .transition(.opacity)
            } else {
                Text(
                    chosen.isEmpty
                        ? "Pick up to ten photos and videos."
                        : "Add another and it becomes a carousel."
                )
                .font(.spaceWhisper)
                .foregroundStyle(Ink.dust)
                .frame(maxWidth: .infinity)
                .transition(.opacity)
            }
        }
        .frame(minHeight: 56)
        .padding(.horizontal, SpaceMetrics.margin)
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Gap.sm) {
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        let shape = RoundedRectangle(
                            cornerRadius: Corner.sm, style: .continuous)
                        Button {
                            guard index != front else { return }
                            Haptics.tick()
                            withAnimation(.lively) { front = index }
                        } label: {
                            Picture(id: tile.picture)
                                .frame(width: 44, height: 44)
                                .overlay {
                                    if tile.clip != nil {
                                        Image(systemName: "play.fill")
                                            .font(.spaceIcon(.small))
                                            .foregroundStyle(Ink.onPhoto)
                                            .shadow(radius: 3)
                                    }
                                }
                                .clipShape(shape)
                                .overlay {
                                    shape.strokeBorder(
                                        index == front ? Ink.paper : Ink.glass,
                                        lineWidth: index == front ? 2 : 1)
                                }
                                .scaleEffect(index == front ? 1 : 0.86)
                        }
                        .buttonStyle(.press)
                        .id(tile.id)
                        .accessibilityLabel(
                            tile.clip.map {
                                "\(ordinal(index)), video, \(ClipLength.spoken($0.edit.length))"
                            } ?? "\(ordinal(index)) photo"
                        )
                        .accessibilityHint("Shows it on top")
                        .accessibilityAddTraits(index == front ? .isSelected : [])
                    }
                }
                .padding(.horizontal, Gap.xs)
                .frame(minHeight: 48)
            }
            .onChange(of: front) { _, now in
                guard chosen.indices.contains(now) else { return }
                withAnimation(.settle) { proxy.scrollTo(chosen[now], anchor: .center) }
            }
        }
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
                .font(.spaceIcon(.medium, weight: .bold))
                .foregroundStyle(possible ? Ink.paper : Ink.faint)
                .frame(width: 44, height: 44)
                .background(Ink.lifted, in: Circle())
        }
        .buttonStyle(.press)
        .disabled(!possible)
        .accessibilityLabel(label)
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: Gap.hair) {
            HStack {
                picker
                Spacer()
                Text("\(chosen.count) of \(Self.limit)")
                    .font(.spaceSmall)
                    .monospacedDigit()
                    .foregroundStyle(refused ? Ink.paper : Ink.dust)
                    .offset(x: nudge)
                    .accessibilityLabel("\(chosen.count) of \(Self.limit) chosen")
            }
            .padding(.horizontal, SpaceMetrics.margin)

        }
        .padding(.top, Gap.sm)
    }

    private var picker: some View {
        let label = PickerLabel(
            title: chosen.isEmpty ? "Choose photos or videos" : "Add more", busy: opening)
        return PhotosPicker(
            selection: $picks, maxSelectionCount: Self.limit, selectionBehavior: .ordered,
            matching: .any(of: [.images, .videos]), preferredItemEncoding: .current,
            photoLibrary: .shared()
        ) { label }
        .buttonStyle(.press)
        .disabled(opening)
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
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func toggle(_ key: String) {
        if let index = chosen.firstIndex(of: key) {
            Haptics.tick()
            withAnimation(.lively) {
                draft.photos.remove(at: index)
                if front > index || front == chosen.count { front = max(front - 1, 0) }
            }
            picks.removeAll { $0.itemIdentifier == key }
            clips.removeValue(forKey: key)?.discard()
            draft.clips[key] = nil
        } else if chosen.count < Self.limit {
            Haptics.tick()
            withAnimation(.lively) {
                draft.photos.append(key)
                front = chosen.count - 1
            }
        } else {
            refuse()
        }
    }

    private func refuse() {
        Haptics.warning()
        refusals += 1
        withAnimation(.settle) { refused = true }
        withAnimation(.quick) { nudge = 8 }
        Task {
            try? await Task.sleep(for: .milliseconds(70))
            withAnimation(.pop) { nudge = 0 }
        }
    }

    private func close() {
        if dirty {
            asksDiscard = true
        } else {
            ui.composing = false
        }
    }

    private func post() {
        guard canPost else { return }
        Haptics.tap()
        writing = false
        problem = nil
        posting = true
        Task {
            do {
                let published = try await model.publish(
                    chosen.compactMap { clips[$0]?.upload ?? uploads[$0] }, draft.caption,
                    request: draft.request)
                fly { published }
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

    private func fly(_ publish: @escaping () -> String?) {
        guard !reduceMotion else { return land(publish()) }
        withAnimation(.fade) { sending = true }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            land(publish())
        }
    }

    private func land(_ postID: String?) {
        ui.droppedPostID = postID
        ui.tab = .home
        ui.composing = false
    }

    private func open() {
        let ids = picks.compactMap(\.itemIdentifier)
        for id in chosen where !ids.contains(id) { toggle(id) }
        let added = picks.filter { pick in !chosen.contains { $0 == pick.itemIdentifier } }
        guard !added.isEmpty else { return }
        opening = true
        problem = nil
        loading = Task {
            for pick in added {
                guard let id = pick.itemIdentifier else { continue }
                if pick.isVideo {
                    if await !addClip(pick, as: id) { picks.removeAll { $0.itemIdentifier == id } }
                } else if let upload = await pick.upload() {
                    guard !Task.isCancelled else { return }
                    uploads[id] = upload
                    model.pictures.hold(upload, as: id)
                    toggle(id)
                } else {
                    problem = "That photo wouldn't open. Try another."
                    picks.removeAll { $0.itemIdentifier == id }
                }
            }
            opening = false
        }
    }
}

extension ComposeScreen {
    private func addClip(_ pick: PhotosPickerItem, as id: String) async -> Bool {
        let file = try? await pick.loadTransferable(type: PickedVideo.self)?.file
        guard let file, let source = try? await ClipSource(file) else {
            if let file { try? FileManager.default.removeItem(at: file) }
            problem = "That video wouldn't open. Try another."
            return false
        }
        guard !Task.isCancelled,
            let edit = await ask(source, ClipEdit(duration: source.duration))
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
        toggle(id)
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
    // A Live Photo also offers its movie.
    fileprivate var isVideo: Bool {
        supportedContentTypes.contains { $0.conforms(to: .movie) }
            && !supportedContentTypes.contains { $0.conforms(to: .image) }
    }

    fileprivate func upload() async -> SpaceUpload? {
        guard let data = try? await loadTransferable(type: Data.self) else { return nil }
        return await SpacePictures.jpeg(data, edge: 1920)
    }
}

private struct PickerLabel: View {
    let title: LocalizedStringKey
    let busy: Bool

    var body: some View {
        HStack(spacing: Gap.sm) {
            if busy {
                ProgressView().controlSize(.small).tint(Ink.paper)
            } else {
                Image(systemName: "photo.on.rectangle.angled").font(.spaceIcon(.small))
            }
            Text(title)
        }
        .font(.spaceLabel)
        .foregroundStyle(Ink.paper)
        .padding(.horizontal, Gap.lg)
        .frame(height: 44)
        .background(Ink.lifted, in: Capsule())
    }
}

private struct ComposePull: Equatable {
    var sideways: Bool?
    var x: CGFloat = 0
}

private struct ComposeTile: Identifiable {
    let id: String
    let picture: String
    let clip: ComposeClip?
}

private struct ComposePile: View {
    let tiles: [ComposeTile]
    let pictures: SpacePictures
    @Binding var front: Int
    let remove: (String) -> Void
    let edit: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .lively))
    private var pull = ComposePull()

    private var arrival: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.3, anchor: .bottom)
                .combined(with: .offset(y: 150))
                .combined(with: .opacity),
            removal: .scale(scale: 0.7).combined(with: .opacity))
    }

    var body: some View {
        VStack(spacing: Gap.sm) {
            GeometryReader { geo in
                let size = printSize(in: geo.size)
                ZStack {
                    if tiles.isEmpty {
                        emptyPrint(size).transition(.opacity)
                    }
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        card(tile, index, size)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .simultaneousGesture(swipe)
            }
            .frame(height: 222)

            ZStack {
                if tiles.count > 1 {
                    CarouselDots(count: tiles.count, index: min(front, tiles.count - 1))
                        .transition(.opacity)
                }
            }
            .frame(height: 20)
        }
        .padding(.top, Gap.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your post")
    }

    private func printSize(in area: CGSize) -> CGSize {
        let aspect = tiles.first.map { pictures.printAspect($0.picture) } ?? 1.5
        let maxWidth = area.width - 2 * (SpaceMetrics.margin + 24)
        let maxHeight = area.height - 14
        let width = max(min(maxWidth, maxHeight * aspect), 1)
        return CGSize(width: width, height: width / aspect)
    }

    private func emptyPrint(_ size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
            .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.5, dash: [7, 7]))
            .frame(width: size.width, height: size.height)
            .overlay {
                VStack(spacing: Gap.md) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.spaceIcon(.hero, weight: .light))
                    Text("Pick a photo or a video below")
                        .font(.spaceWhisper)
                }
                .foregroundStyle(Ink.dust)
            }
            .accessibilityElement(children: .combine)
    }

    private func card(_ tile: ComposeTile, _ index: Int, _ size: CGSize) -> some View {
        let rel = index - front
        let depth = CGFloat(min(abs(rel), 3))
        let side: CGFloat = rel > 0 ? 1 : (rel < 0 ? -1 : 0)
        let drag = rel == 0 ? pull.x : 0
        let shape = RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
        return Picture(id: tile.picture)
            .frame(width: size.width, height: size.height)
            .overlay {
                if let clip = tile.clip {
                    ClipMark(clip: clip, isFront: rel == 0) { edit(tile.id) }
                }
            }
            .clipShape(shape)
            .overlay { shape.fill(Ink.scrim.opacity(0.32 * depth)) }
            .overlay { shape.strokeBorder(Ink.glass, lineWidth: 1) }
            .overlay(alignment: .topTrailing) {
                if rel == 0 {
                    Button {
                        remove(tile.id)
                    } label: {
                        GlassIcon(symbol: "xmark", size: 34)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.press)
                    .padding(Gap.xs)
                    .accessibilityLabel(
                        tile.clip == nil
                            ? "Remove photo \(index + 1) from the post"
                            : "Remove video \(index + 1) from the post"
                    )
                    .transition(.opacity)
                }
            }
            .shadow(color: Ink.scrim, radius: rel == 0 ? 20 : 8, y: rel == 0 ? 12 : 4)
            .scaleEffect(1 - 0.06 * depth)
            .rotationEffect(.degrees(Double(side * 5 * depth + drag / 24)))
            .offset(x: side * 18 * depth + drag, y: 5 * depth)
            .opacity(abs(rel) > 3 ? 0 : 1)
            .zIndex(Double(20 - abs(rel)))
            .onTapGesture {
                guard rel != 0 else { return edit(tile.id) }
                Haptics.tick()
                withAnimation(.lively) { front = index }
            }
            .transition(arrival)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($pull) { value, state, _ in
                if state.sideways == nil {
                    state.sideways = abs(value.translation.width) > abs(value.translation.height)
                }
                guard state.sideways == true, tiles.count > 1 else { return }
                let x = value.translation.width
                let atEdge = (front == 0 && x > 0) || (front == tiles.count - 1 && x < 0)
                state.x = atEdge ? x * 0.25 : x
            }
            .onEnded { value in
                let x = value.translation.width
                guard tiles.count > 1, abs(x) > abs(value.translation.height) else { return }
                let flick = value.predictedEndTranslation.width
                var next = front
                if x < -48 || flick < -220 {
                    next = min(front + 1, tiles.count - 1)
                } else if x > 48 || flick > 220 {
                    next = max(front - 1, 0)
                }
                guard next != front else { return }
                Haptics.tick()
                withAnimation(.lively) { front = next }
            }
    }
}

private struct ClipMark: View {
    let clip: ComposeClip
    let isFront: Bool
    let edit: () -> Void

    private var isPreparing: Bool {
        if case .preparing = clip.state { true } else { false }
    }

    var body: some View {
        Color.clear
            .overlay {
                switch clip.state {
                case .preparing:
                    ZStack {
                        Circle().stroke(Ink.glass, lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: max(clip.progress, 0.02))
                            .stroke(Ink.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 44, height: 44)
                    .padding(Gap.sm)
                    .background(Ink.scrim, in: Circle())
                    .animation(.settle, value: clip.progress)
                case .ready: EmptyView()
                case .failed(let error): failure(error)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Label(ClipLength.clock(clip.edit.length), systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.spaceTiny)
                    .monospacedDigit()
                    .foregroundStyle(Ink.onPhoto)
                    .padding(.horizontal, Gap.sm).padding(.vertical, Gap.xs)
                    .background(Ink.scrim, in: Capsule())
                    .padding(Gap.md)
                    .accessibilityElement()
                    .accessibilityLabel("Video, \(ClipLength.spoken(clip.edit.length))")
                    .accessibilityValue(isPreparing ? Text("Being prepared") : Text(verbatim: ""))
                    .accessibilityHint("Opens the clip to trim it")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { edit() }
            }
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!isFront)
    }

    private func failure(_ error: ClipError) -> some View {
        VStack(spacing: Gap.xs) {
            Text(
                error == .tooLarge
                    ? "This video is too large. Try a shorter trim." : "Couldn't prepare the video."
            )
            .font(.spaceSmall)
            .foregroundStyle(Ink.onPhoto)
            .multilineTextAlignment(.center)
            if error == .failed {
                Button("Try again") {
                    Haptics.tap()
                    clip.prepare()
                }
                .font(.spaceLabel)
                .foregroundStyle(Ink.accent)
                .frame(minHeight: 44)
            }
        }
        .padding(Gap.md)
        .background(Ink.shade, in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous))
        .padding(Gap.lg)
    }
}
