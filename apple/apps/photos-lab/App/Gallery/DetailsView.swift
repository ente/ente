import EnteComponents
import SwiftUI

struct DetailsView: View {
    @Environment(\.entePalette) private var palette
    let photo: Photo

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnteSpacing.xl) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(photo.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                        .font(EnteTypography.heading2)
                    Text(photo.date.formatted(date: .omitted, time: .shortened))
                        .foregroundStyle(palette.mutedText)
                }
                MenuGroup {
                    PropertyRow(Strings.type, value: Strings.type(photo))
                    EnteDivider()
                    PropertyRow(Strings.dimensions, value: Strings.dimensions(photo.size))
                    if let duration = photo.duration {
                        EnteDivider()
                        PropertyRow(Strings.duration, value: duration.clock)
                    }
                }
            }
            .padding(20).padding(.top, 12)
        }
    }
}
