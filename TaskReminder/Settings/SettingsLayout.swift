import SwiftUI

/// One compact label column keeps controls near the text in embedded and standalone settings.
struct SettingsRow<Content: View>: View {
    let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).font(.system(size: 12)).foregroundColor(.textSecondary)
                .frame(width: 142, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
        .frame(minHeight: 30)
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    let icon: String
    private let content: Content

    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .medium))
            WorkspaceDivider()
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceSurface())
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }
}
