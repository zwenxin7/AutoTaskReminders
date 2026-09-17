import SwiftUI

struct HabitAlertView: View {
    let habit: HabitItem
    let onStart: () -> Void
    let onSkip: () -> Void
    let onComplete: () -> Void
    
    var body: some View {
        VStack(spacing: Spacing.lg) {
            HStack {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.habitBadge)
                Text("Time to Build a Habit").titleStyle()
            }
            .padding(.top, Spacing.lg)
            
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack {
                    Image(systemName: habit.category.sfSymbolName)
                        .foregroundColor(Color.habitColor(for: habit.category))
                    Text(habit.name).subtitleStyle()
                }
                Text("\(timeString(habit.preferredTimeStartMinutes)) – \(timeString(habit.preferredTimeEndMinutes))").captionStyle()
                HStack {
                    Label("\(habit.currentStreak) day streak", systemImage: "flame.fill")
                        .foregroundColor(.primaryOrange).font(.caption)
                    Text("|").captionStyle()
                    Label("Best: \(habit.longestStreak) days", systemImage: "trophy.fill")
                        .foregroundColor(.primaryYellow).font(.caption)
                }
            }
            .cardStyle()
            .padding(.horizontal, Spacing.xl)
            
            Text(streakText(habit.currentStreak, habit.longestStreak))
                .bodyStyle().multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xl)
            
            HStack(spacing: Spacing.lg) {
                Button("Skip Today") { onSkip() }.buttonStyle(GhostButtonStyle())
                Button("Start Habit") { onStart() }.buttonStyle(PrimaryButtonStyle(color: .primaryGreen))
                Button("Done") { onComplete() }.buttonStyle(PrimaryButtonStyle(color: .primaryGreen))
            }
            .padding(.bottom, Spacing.lg)
        }
        .padding()
        .frame(width: 520)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
    }
    
    func timeString(_ min: Int) -> String { String(format: "%02d:%02d", min / 60, min % 60) }
    
    func streakText(_ current: Int, _ longest: Int) -> String {
        if current == 0 { return "Every expert was once a beginner. Start now!" }
        if current < 3 { return "You're building momentum. Keep it up!" }
        if current < 7 { return "You're on fire! Don't break the chain!" }
        if current >= longest { return "\(current)-day streak! You're unstoppable!" }
        return "\(current)-day streak! One more day to break your record!"
    }
}
