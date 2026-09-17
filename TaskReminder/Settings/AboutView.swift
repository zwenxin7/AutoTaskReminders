import SwiftUI

struct AboutView: View {
    var body: some View {
        VStack(spacing: Spacing.xl) {
            Spacer()
            
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 64))
                .foregroundColor(.primaryOrange)
            
            Text("TaskReminder")
                .font(.system(size: 24, weight: .bold))
            
            Text("Version 1.0.0")
                .bodyStyle()
            
            Text("Stay on top of your tasks and build lasting habits.")
                .bodyStyle()
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xxl)
            
            VStack(spacing: 4) {
                Text("Built with SwiftUI + EventKit + Core Data")
                    .captionStyle()
                Text("SF Symbols by Apple")
                    .captionStyle()
                Text("Sound effects from freesound.org")
                    .captionStyle()
            }
            
            Spacer()
        }
        .padding()
    }
}
