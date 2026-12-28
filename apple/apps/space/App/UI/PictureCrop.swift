import ImageIO
import PhotosUI
import SwiftUI

struct PictureFrame: Equatable {
    var scale: CGFloat = 1
    var offset = CGSize.zero

    static let zoom: ClosedRange<CGFloat> = 1...3

    func settled(for picture: UIImage) -> PictureFrame {
        let scale = min(max(scale, Self.zoom.lowerBound), Self.zoom.upperBound)
        let fill = picture.size.fill
        let reach = CGSize(
            width: (fill.width * scale - 1) / 2, height: (fill.height * scale - 1) / 2)
        return PictureFrame(
            scale: scale,
            offset: CGSize(
                width: min(max(offset.width, -reach.width), reach.width),
                height: min(max(offset.height, -reach.height), reach.height)))
    }

    func jpeg(_ picture: UIImage) -> Data {
        let side: CGFloat = 512
        let fill = picture.size.fill
        let size = CGSize(width: fill.width * scale * side, height: fill.height * scale * side)
        let origin = CGPoint(
            x: (side - size.width) / 2 + offset.width * side,
            y: (side - size.height) / 2 + offset.height * side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .jpegData(withCompressionQuality: 0.82) { _ in
                picture.draw(in: CGRect(origin: origin, size: size))
            }
    }
}

extension CGSize {
    fileprivate var fill: CGSize {
        width >= height
            ? CGSize(width: width / height, height: 1) : CGSize(width: 1, height: height / width)
    }
}

struct PictureCrop: View {
    let picture: UIImage
    @Binding var frame: PictureFrame
    let diameter: CGFloat

    @State private var dragStart: CGSize?
    @State private var pinchStart: CGFloat?

    var body: some View {
        Image(uiImage: picture)
            .resizable().scaledToFill()
            .frame(width: diameter, height: diameter)
            .scaleEffect(frame.scale)
            .offset(x: frame.offset.width * diameter, y: frame.offset.height * diameter)
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .overlay { Circle().strokeBorder(Ink.glass, lineWidth: 1) }
            .contentShape(Circle())
            .gesture(drag.simultaneously(with: pinch))
            .accessibilityElement()
            .accessibilityLabel("Your picture")
            .accessibilityHint("Drag to move it. Pinch to zoom.")
            .accessibilityAdjustableAction { direction in
                frame.scale += direction == .increment ? 0.25 : -0.25
                frame = frame.settled(for: picture)
            }
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = dragStart ?? frame.offset
                dragStart = start
                frame.offset = CGSize(
                    width: start.width + value.translation.width / diameter,
                    height: start.height + value.translation.height / diameter)
            }
            .onEnded { _ in
                dragStart = nil
                settle()
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? frame.scale
                pinchStart = start
                frame.scale = min(max(start * value.magnification, 0.8), 3.6)
            }
            .onEnded { _ in
                pinchStart = nil
                settle()
            }
    }

    private func settle() {
        let settled = frame.settled(for: picture)
        guard settled != frame else { return }
        Haptics.soft(0.5)
        withAnimation(.settle) { frame = settled }
    }
}

@MainActor
@Observable
final class PickedPicture {
    private(set) var picture: UIImage?
    private(set) var isOpening = false
    private(set) var isUnreadable = false
    var frame = PictureFrame()

    var change: AvatarChange? { picture.map { .replace(picture: frame.jpeg($0)) } }

    // Another one can be picked while a slow one is still on its way.
    func open(_ load: () async -> UIImage?) async {
        isOpening = true
        let loaded = await load()
        guard !Task.isCancelled else { return }
        withAnimation(.lift) {
            isOpening = false
            isUnreadable = loaded == nil
            if let loaded {
                picture = loaded
                frame = PictureFrame()
            }
        }
    }

    func remove() {
        picture = nil
        isOpening = false
    }
}

extension PhotosPickerItem {
    // A camera original can be 48 megapixels. The crop only needs enough to fill 512 at 3x zoom.
    func picture() async -> UIImage? {
        guard let data = try? await loadTransferable(type: Data.self),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = source.upright(edge: 2048)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

// A picture that is still in iCloud can take a while.
struct OpeningMark: View {
    var body: some View {
        ProgressView()
            .tint(Ink.onPhoto)
            .padding(Gap.md)
            .background(Ink.scrim, in: Circle())
    }
}
