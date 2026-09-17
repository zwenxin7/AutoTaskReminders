import SwiftUI

struct EmptyTaskView: View {
    var body: some View {
        VStack(spacing: Spacing.xl) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundColor(.primaryGreen)
            Text("All Caught Up!").titleStyle()
            Text("No pending tasks. Take a break or start a new habit.")
                .bodyStyle()
                .multilineTextAlignment(.center)
        }
        .padding(Spacing.xxl)
        .frame(width: 350, height: 250)
    }
}

struct RemindersPermissionDeniedView: View {
    var body: some View {
        VStack(spacing: Spacing.lg) {
            Image(systemName: "lock.shield")
                .font(.system(size: 36))
                .foregroundColor(.primaryRed)
            Text("Reminders Access Required").titleStyle()
            Text("Please enable Reminders access in System Settings → Privacy & Security → Reminders → TaskReminder")
                .bodyStyle()
                .multilineTextAlignment(.center)
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(Spacing.xxl)
        .frame(width: 400, height: 280)
    }
}
