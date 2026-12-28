import SwiftUI

struct WelcomeScreen<More: View>: View {
    let title: LocalizedStringKey
    let start: () -> Void
    @ViewBuilder let more: More

    var body: some View {
        VStack(spacing: Gap.md) {
            Spacer()
            Image.space
                .resizable()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: Corner.xl))
                .accessibilityHidden(true)
            Text("More social, less media.")
                .font(.spaceLead)
                .foregroundStyle(Ink.paper)
            Text("Everyday photos for your friends and family.")
                .font(.spaceName)
                .foregroundStyle(Ink.dust)
            Spacer()
            PrimaryAction(title: title, action: start)
            more
        }
        .multilineTextAlignment(.center)
        .padding(SpaceMetrics.margin)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
