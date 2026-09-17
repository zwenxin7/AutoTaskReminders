import SwiftUI

struct LongTermWeeklyReviewPromptView: View {
    let taskCount: Int
    let onReview: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Label("Plan Long-Term Anchors", systemImage: "calendar.badge.clock")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.primaryBlue)
            Text("A new Monday–Sunday week is ready. Choose up to three of your \(taskCount) long-term tasks and confirm 5–7 Anchors around your current schedule.")
                .font(.system(size: 14))
                .foregroundColor(.textSecondary)
            HStack {
                Button("Later", action: onLater).buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Review Week", action: onReview)
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            }
        }
        .padding(Spacing.xl)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
    }
}
