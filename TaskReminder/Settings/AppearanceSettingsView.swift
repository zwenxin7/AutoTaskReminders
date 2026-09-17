import SwiftUI

struct AppearanceSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    
    var body: some View {
        Group {
            if embedded {
                content
            } else {
                ScrollView { content.padding() }
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
                Text("Popup").subtitleStyle()
                Picker("Popup size:", selection: $settings.popupSize) {
                    Text("Small").tag(PopupSize.small)
                    Text("Medium").tag(PopupSize.medium)
                    Text("Large").tag(PopupSize.large)
                }
                .pickerStyle(.segmented)
                
                Divider()
                
                Text("Sound").subtitleStyle()
                Toggle("Enable sound", isOn: $settings.soundEnabled)
                HStack {
                    Text("Volume:")
                    Slider(value: $settings.soundVolume, in: 0...1.0)
                        .frame(width: 150)
                    Text("\(Int(settings.soundVolume * 100))%")
                        .captionStyle()
                }
                Picker("Sound:", selection: $settings.selectedSoundName) {
                    Text("Default").tag("default")
                    Text("Chime").tag("chime")
                    Text("Bell").tag("bell")
                }
                .pickerStyle(.menu)
                .disabled(!settings.soundEnabled)
                
                Divider()
                
                Text("Feedback").subtitleStyle()
                Toggle("Haptic feedback", isOn: $settings.hapticEnabled)
                Toggle("Celebration animation", isOn: $settings.celebrationEnabled)
        }
    }
}
