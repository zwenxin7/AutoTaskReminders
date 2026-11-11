import SwiftUI

struct AppearanceSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings

    var body: some View {
        Group {
            if embedded { content }
            else { ScrollView { content.padding() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !embedded { Text("Sound & feedback").subtitleStyle() }
            Toggle("Play reminder sounds", isOn: $settings.soundEnabled)
                .accessibilityIdentifier("settings-sound-enabled")
            if settings.soundEnabled {
                SettingsRow("Volume") {
                    Slider(value: $settings.soundVolume, in: 0...1).frame(width: 140)
                        .accessibilityLabel("Reminder sound volume")
                    Text("\(Int(settings.soundVolume * 100))%")
                        .font(.system(size: 11)).monospacedDigit().foregroundColor(.textSecondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }
            Toggle("Haptic feedback", isOn: $settings.hapticEnabled)
            Toggle("Celebration animation", isOn: $settings.celebrationEnabled)
        }
        .font(.system(size: 12))
    }
}
