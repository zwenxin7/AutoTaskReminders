import SwiftUI

struct SettingsView: View {
    @StateObject private var settingsManager = SettingsManager.shared
    @State private var selectedTab = 0
    
    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(0)
            ScheduleSettingsView()
                .tabItem { Label("Schedule", systemImage: "clock") }
                .tag(1)
            HabitSettingsView()
                .tabItem { Label("Habits", systemImage: "leaf") }
                .tag(2)
            AppearanceSettingsView()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
                .tag(3)
            AboutView()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(4)
        }
        .padding()
        .frame(minWidth: 600, minHeight: 450)
        .background(Color.cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.borderColor, lineWidth: 1)
        )
    }
}
