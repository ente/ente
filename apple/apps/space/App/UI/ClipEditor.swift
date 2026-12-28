import AVFoundation
import SwiftUI

@MainActor
@Observable
private final class ClipPlayback {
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
    private enum Mode: Hashable { case trim, cover }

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
            HStack {
                Button {
                    finish(nil)
                } label: {
                    GlassIcon(symbol: "xmark")
                }
                .buttonStyle(.press)
                .accessibilityLabel("Cancel")
                Spacer()
                Text("Your clip").font(.spaceName).foregroundStyle(Ink.paper)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                SpaceButton(title: "Done", style: .pill) {
                    Haptics.tap()
                    finish(edit)
                }
            }
            .padding(.horizontal, SpaceMetrics.margin)
            .padding(.top, Gap.xl)

            VideoLayer(player: playback.player)
                .aspectRatio(source.size.width / source.size.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
                .overlay {
                    if !playback.isPlaying, mode == .trim {
                        GlassIcon(symbol: "play.fill", size: 64)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard mode == .trim else { return }
                    if playback.isPlaying { playback.pause() } else { playback.play(edit) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if source.hasSound {
                        Button {
                            Haptics.tick()
                            edit.isMuted.toggle()
                            playback.player.isMuted = edit.isMuted
                        } label: {
                            GlassIcon(
                                symbol: edit.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                size: 36)
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(edit.isMuted ? "Turn sound on" : "Turn sound off")
                        .padding(Gap.sm)
                    }
                }
                .padding(.horizontal, SpaceMetrics.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            SegmentedPill(
                selection: $mode,
                options: [
                    .init(value: .trim, title: "Trim"),
                    .init(value: .cover, title: "Cover"),
                ],
                expand: false
            )
            .onChange(of: mode) { _, next in
                if next == .cover { playback.show(edit.cover) } else { playback.play(edit) }
            }

            Group {
                switch mode {
                case .trim:
                    TrimStrip(source: source, edit: $edit, drag: playback.show) {
                        playback.play(edit)
                    }
                case .cover:
                    CoverStrip(source: source, edit: $edit) { playback.show(edit.cover) }
                }
            }
            .frame(height: 56)

            Text(
                mode == .trim
                    ? "\(ClipLength.short(edit.length)) of up to 20 seconds"
                    : "The picture friends see before it plays."
            )
            .font(.spaceWhisper)
            .foregroundStyle(Ink.dust)
            .padding(.bottom, Gap.lg)
        }
        .background(Ink.canvas.ignoresSafeArea())
        .presentationBackground(Ink.canvas)
        .presentationCornerRadius(Corner.xl)
        .interactiveDismissDisabled()
        .onAppear {
            SpaceVideos.useSound(false)
            playback.player.isMuted = edit.isMuted
            playback.play(edit)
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
        ) { _ in if playback.isPlaying { playback.play(edit) } }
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
                            Haptics.tick()
                            withAnimation(.settle) {
                                edit.slide(to: point.x / scale - edit.length / 2)
                            }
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
                .strokeBorder(Ink.paper, lineWidth: 3)
                .contentShape(Rectangle())
                .frame(width: edit.length * scale)
                .id("selection")
                .highPriorityGesture(
                    dragging(scale, proxy) { $0.slide(to: $0.start + $1) }
                )
                .overlay(alignment: .leading) {
                    grip("chevron.compact.left", scale, proxy) { $0.moveStart(to: $0.start + $1) }
                        .offset(x: -Self.grip)
                }
                .overlay(alignment: .trailing) {
                    grip("chevron.compact.right", scale, proxy, atEnd: true) {
                        $0.moveEnd(to: $0.end + $1)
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
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Ink.canvas)
            .frame(width: Self.grip)
            .frame(maxHeight: .infinity)
            .background(
                Ink.paper,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: atEnd ? 0 : Corner.xs,
                    bottomLeadingRadius: atEnd ? 0 : Corner.xs,
                    bottomTrailingRadius: atEnd ? Corner.xs : 0,
                    topTrailingRadius: atEnd ? Corner.xs : 0, style: .continuous)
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
                        edit.moveCover(to: edit.start + value.location.x / width * edit.length)
                        show()
                    }
                )
                .padding(.horizontal, SpaceMetrics.margin)
        }
    }
}

private struct ClipFilm: View {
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
                    .frame(width: width / CGFloat(count), height: 56)
                    .clipped()
            }
        }
        .frame(width: width, height: 56)
        .background(Ink.lifted)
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
                }
            }
            .task(id: time) {
                guard let frame = try? await source.frame(at: time) else { return }
                withAnimation(.fade) { image = frame }
            }
    }
}
