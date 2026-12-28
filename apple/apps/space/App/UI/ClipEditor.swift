import AVFoundation
import SwiftUI

@MainActor
@Observable
private final class ClipPlayback {
    // SwiftUI makes one of these each time it draws the composer, and keeps only the first.
    @ObservationIgnored private(set) lazy var player = AVPlayer(url: source.file)
    private(set) var isPlaying = false
    @ObservationIgnored private let source: ClipSource
    @ObservationIgnored private var wanted: CMTime?
    @ObservationIgnored private var isSeeking = false

    init(_ source: ClipSource) { self.source = source }

    func play(_ edit: ClipEdit) {
        player.currentItem?.forwardPlaybackEndTime = source.time(edit.end)
        isPlaying = true
        seek(to: edit.start)
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func show(_ time: Double) {
        pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
        seek(to: time)
    }

    // A seek that starts before the last one ended cancels it, so a fast drag would show nothing.
    private func seek(to time: Double) {
        wanted = source.time(time)
        guard !isSeeking else { return }
        isSeeking = true
        Task {
            while let next = wanted {
                wanted = nil
                await player.seek(to: next, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            isSeeking = false
            if isPlaying { player.play() }
        }
    }
}

struct ClipEditor: View {
    private enum Mode { case trim, cover }

    let source: ClipSource
    let finish: (ClipEdit?) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var edit: ClipEdit
    @State private var mode = Mode.trim
    @State private var playback: ClipPlayback

    init(source: ClipSource, edit: ClipEdit, finish: @escaping (ClipEdit?) -> Void) {
        self.source = source
        self.finish = finish
        _edit = State(initialValue: edit)
        _playback = State(initialValue: ClipPlayback(source))
    }

    var body: some View {
        VStack(spacing: Gap.lg) {
            header
            screen
            modes
            Group {
                switch mode {
                case .trim: TrimStrip(source: source, edit: $edit, drag: follow, end: replay)
                case .cover: CoverStrip(source: source, edit: $edit) { playback.show(edit.cover) }
                }
            }
            .frame(height: ClipFilm.height)
            Text(hint)
                .font(.spaceWhisper)
                .foregroundStyle(Ink.dust)
                .padding(.bottom, Gap.lg)
        }
        .background(Ink.canvas.ignoresSafeArea())
        .presentationBackground(Ink.canvas)
        .presentationCornerRadius(Corner.xl)
        .interactiveDismissDisabled()
        .onAppear {
            // The person's music plays on, and the silent switch counts.
            SpaceVideos.useSound(false)
            playback.player.isMuted = edit.isMuted
            replay()
        }
        .onDisappear {
            playback.pause()
            SpaceVideos.endSound()
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback.pause() } }
        .onReceive(
            NotificationCenter.default.publisher(
                for: AVPlayerItem.didPlayToEndTimeNotification,
                object: playback.player.currentItem)
        ) { _ in if playback.isPlaying { replay() } }
    }

    private var hint: LocalizedStringKey {
        switch mode {
        case .trim: "\(ClipLength.short(edit.length)) of up to 20 seconds"
        case .cover: "The picture friends see before it plays."
        }
    }

    private var header: some View {
        ZStack {
            Button {
                finish(nil)
            } label: {
                GlassIcon(symbol: "xmark")
            }
            .buttonStyle(.press)
            .accessibilityLabel("Cancel")
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("Your clip")
                .font(.spaceName)
                .foregroundStyle(Ink.paper)
                .accessibilityAddTraits(.isHeader)
            Button {
                Haptics.tap()
                finish(edit)
            } label: {
                Text("Done")
                    .font(.spaceName)
                    .foregroundStyle(Ink.onAccent)
                    .padding(.horizontal, Gap.lg)
                    .frame(height: 44)
                    .background(Ink.accent, in: Capsule())
            }
            .buttonStyle(.press)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.xl)
    }

    private var screen: some View {
        VideoLayer(player: playback.player)
            .aspectRatio(source.size.width / source.size.height, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
            .overlay {
                if !playback.isPlaying, mode == .trim { GlassIcon(symbol: "play.fill", size: 64) }
            }
            .contentShape(Rectangle())
            .onTapGesture { togglePlaying() }
            .accessibilityElement()
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { togglePlaying() }
            .overlay(alignment: .bottomTrailing) {
                if source.hasSound { soundButton }
            }
            .padding(.horizontal, SpaceMetrics.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var soundButton: some View {
        Button {
            Haptics.tick()
            edit.isMuted.toggle()
            playback.player.isMuted = edit.isMuted
        } label: {
            GlassIcon(
                symbol: edit.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", size: 34
            )
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .accessibilityLabel(edit.isMuted ? "Turn sound on" : "Turn sound off")
        .padding(Gap.xs)
    }

    private var modes: some View {
        HStack(spacing: Gap.sm) {
            modeButton("Trim", .trim)
            modeButton("Cover", .cover)
        }
    }

    private func modeButton(_ title: LocalizedStringKey, _ value: Mode) -> some View {
        let isOn = mode == value
        return Button {
            guard !isOn else { return }
            Haptics.tick()
            withAnimation(.settle) { mode = value }
            if value == .cover { playback.show(edit.cover) } else { replay() }
        } label: {
            Text(title)
                .font(.spaceLabel)
                .foregroundStyle(isOn ? Ink.canvas : Ink.dust)
                .padding(.horizontal, Gap.xl)
                .frame(height: 44)
                .background(isOn ? Ink.paper : Ink.lifted, in: Capsule())
        }
        .buttonStyle(.press)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func follow(_ time: Double) { playback.show(time) }

    private func replay() { playback.play(edit) }

    private func togglePlaying() {
        guard mode == .trim else { return }
        if playback.isPlaying { playback.pause() } else { replay() }
    }
}

enum ClipLength {
    static func short(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(
            .units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)))
    }

    static func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }

    static func spoken(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(
            .units(allowed: [.minutes, .seconds], width: .wide))
    }
}

private struct TrimStrip: View {
    private static let grip: CGFloat = 20
    // A long source scrolls, so that twenty seconds stay wide enough to handle.
    private static let mostShown = 30.0

    let source: ClipSource
    @Binding var edit: ClipEdit
    let drag: (Double) -> Void
    let end: () -> Void
    @State private var began: ClipEdit?

    var body: some View {
        GeometryReader { geo in
            let shown = geo.size.width - 2 * (SpaceMetrics.margin + Self.grip)
            let scale = shown / min(source.duration, Self.mostShown)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    ClipFilm(source: source, from: 0, to: source.duration, scale: scale)
                        .onTapGesture { point in
                            change { $0.slide(to: point.x / scale - $0.length / 2) }
                            end()
                        }
                        .overlay(alignment: .leading) { selection(scale, proxy) }
                        .coordinateSpace(.named("film"))
                        .padding(.horizontal, SpaceMetrics.margin + Self.grip)
                }
                .scrollDisabled(source.duration <= Self.mostShown)
                .onAppear { proxy.scrollTo("selection", anchor: .center) }
            }
        }
    }

    private func selection(_ scale: CGFloat, _ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            Ink.scrim.frame(width: edit.start * scale).allowsHitTesting(false)
            Rectangle()
                .strokeBorder(Ink.accent, lineWidth: 3)
                .contentShape(Rectangle())
                .frame(width: edit.length * scale)
                .id("selection")
                .highPriorityGesture(
                    dragging(scale, proxy) { edit, moved in edit.slide(to: edit.start + moved) }
                )
                .adjusts("Selected part", ClipLength.spoken(edit.start)) { step in
                    change { $0.slide(to: $0.start + step) }
                    end()
                }
                .overlay(alignment: .leading) {
                    grip("chevron.compact.left", scale, proxy) { edit, moved in
                        edit.moveStart(to: edit.start + moved)
                    }
                    .adjusts("Start", ClipLength.short(edit.start)) { step in
                        change { $0.moveStart(to: $0.start + step) }
                        end()
                    }
                    .offset(x: -Self.grip)
                }
                .overlay(alignment: .trailing) {
                    grip("chevron.compact.right", scale, proxy, atEnd: true) { edit, moved in
                        edit.moveEnd(to: edit.end + moved)
                    }
                    .adjusts("End", ClipLength.short(edit.end)) { step in
                        change { $0.moveEnd(to: $0.end + step) }
                        end()
                    }
                    .offset(x: Self.grip)
                }
                .zIndex(1)
            Ink.scrim.allowsHitTesting(false)
        }
    }

    private func grip(
        _ symbol: String, _ scale: CGFloat, _ proxy: ScrollViewProxy, atEnd: Bool = false,
        _ move: @escaping (inout ClipEdit, Double) -> Void
    ) -> some View {
        let round = Corner.xs
        return Image(systemName: symbol)
            .font(.spaceIcon(.medium, weight: .bold))
            .foregroundStyle(Ink.onAccent)
            .frame(width: Self.grip)
            .frame(maxHeight: .infinity)
            .background(
                Ink.accent,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: atEnd ? 0 : round, bottomLeadingRadius: atEnd ? 0 : round,
                    bottomTrailingRadius: atEnd ? round : 0, topTrailingRadius: atEnd ? round : 0,
                    style: .continuous)
            )
            .contentShape(Rectangle().inset(by: -Gap.md))
            .highPriorityGesture(dragging(scale, proxy, atEnd: atEnd, move))
    }

    private func dragging(
        _ scale: CGFloat, _ proxy: ScrollViewProxy, atEnd: Bool = false,
        _ move: @escaping (inout ClipEdit, Double) -> Void
    ) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("film"))
            .onChanged { value in
                var next = began ?? edit
                if began == nil { began = edit }
                move(&next, value.translation.width / scale)
                guard next != edit else { return }
                edit = next
                drag(atEnd ? next.end - 0.001 : next.start)
            }
            .onEnded { _ in
                began = nil
                withAnimation(.settle) { proxy.scrollTo("selection") }
                end()
            }
    }

    private func change(_ change: (inout ClipEdit) -> Void) {
        Haptics.tick()
        withAnimation(.settle) { change(&edit) }
    }
}

private struct CoverStrip: View {
    private static let thumb: CGFloat = 40

    let source: ClipSource
    @Binding var edit: ClipEdit
    let show: () -> Void

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width - 2 * SpaceMetrics.margin
            let place = (edit.cover - edit.start) / edit.length * width
            ClipFilm(source: source, from: edit.start, to: edit.end, scale: width / edit.length)
                .clipShape(RoundedRectangle(cornerRadius: Corner.xs, style: .continuous))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Corner.xs, style: .continuous)
                        .strokeBorder(Ink.paper, lineWidth: 3)
                        .frame(width: Self.thumb)
                        .offset(x: min(max(place - Self.thumb / 2, 0), width - Self.thumb))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { value in
                        move(to: edit.start + value.location.x / width * edit.length)
                    }
                )
                .adjusts("Cover", ClipLength.short(edit.cover - edit.start)) { step in
                    move(to: edit.cover + step)
                }
                .padding(.horizontal, SpaceMetrics.margin)
        }
    }

    private func move(to time: Double) {
        edit.moveCover(to: time)
        show()
    }
}

private struct ClipFilm: View {
    static let height: CGFloat = 56

    let source: ClipSource
    let from: Double
    let to: Double
    let scale: CGFloat

    var body: some View {
        let width = (to - from) * scale
        let count = max(1, Int((width / 44).rounded(.up)))
        LazyHStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                let step = (to - from) / Double(count)
                ClipFrame(source: source, time: from + (Double(index) + 0.5) * step)
                    .frame(width: width / CGFloat(count), height: Self.height)
                    .clipped()
            }
        }
        .frame(width: width, height: Self.height)
        .background(Ink.lifted)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

private struct ClipFrame: View {
    let source: ClipSource
    let time: Double
    @State private var image: CGImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .transition(.opacity)
                }
            }
            .task(id: time) {
                guard let frame = try? await source.frame(at: time) else { return }
                withAnimation(.fade) { image = frame }
            }
    }
}

extension View {
    fileprivate func adjusts(
        _ label: LocalizedStringKey, _ value: String, by step: @escaping (Double) -> Void
    ) -> some View {
        accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(value)
            .accessibilityAdjustableAction { step($0 == .increment ? 0.5 : -0.5) }
    }
}
