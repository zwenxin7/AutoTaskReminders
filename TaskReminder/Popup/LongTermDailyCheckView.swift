import SwiftUI

struct LongTermDailyCheckView: View {
    let anchor: LongTermAnchor
    let onConfirm: () -> Void
    let onMove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            Label("Today's Long-Term Anchor", systemImage: "scope")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.accentColor)
            Text(anchor.title)
                .font(.system(size: 18, weight: .semibold))
            Text("\(anchor.startDate.formatted(date: .omitted, time: .shortened))–\(anchor.endDate.formatted(date: .omitted, time: .shortened))")
                .foregroundColor(.textSecondary)
            Text("Confirm the implementation intention for today, or move it to another free slot. Not answering will not cancel the confirmed Anchor.")
                .font(.system(size: 13))
                .foregroundColor(.textSecondary)
            HStack {
                Button("Move in Weekly Calendar", action: onMove)
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Confirm", action: onConfirm)
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(Spacing.xl)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
        .listTheme(LongTermStore.shared.plans.first(where: { $0.id == anchor.planID })?.taskTypeListIdentifier)
    }
}
