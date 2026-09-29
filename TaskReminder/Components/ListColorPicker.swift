import SwiftUI
import AppKit

struct ListColorPicker: View {
    let listID: String
    let listName: String
    let onClose: () -> Void

    @ObservedObject private var themes = ListThemeStore.shared
    @State private var draftHex = "#5B8DEF"
    @State private var customColor = Color(hex: "#5B8DEF")
    @State private var error: String?
    @State private var initialized = false

    private var editable: Bool { themes.lists[listID]?.isColorEditable == true }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text("\(listName) Color").subtitleStyle()
            if editable {
                HStack(spacing: Spacing.sm) {
                    ForEach(ListThemeStore.presets, id: \.self) { hex in
                        Button {
                            draftHex = hex
                            customColor = Color(hex: hex)
                        } label: {
                            Circle().fill(Color(hex: hex))
                                .frame(width: 22, height: 22)
                                .padding(4)
                                .overlay(Circle().stroke(Color.textPrimary,
                                    lineWidth: draftHex.caseInsensitiveCompare(hex) == .orderedSame ? 2 : 0))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Select \(hex) color")
                    }
                }
                ColorPicker("Custom color", selection: $customColor, supportsOpacity: false)
                    .onChange(of: customColor) { value in
                        guard let rgb = NSColor(value).usingColorSpace(.deviceRGB) else { return }
                        draftHex = String(format: "#%02X%02X%02X",
                            Int((rgb.redComponent * 255).rounded()),
                            Int((rgb.greenComponent * 255).rounded()),
                            Int((rgb.blueComponent * 255).rounded()))
                    }
            } else {
                Label("Apple Reminders does not allow editing this list's color.", systemImage: "lock")
                    .captionStyle()
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Preview").captionStyle()
                Text(listName).font(.system(size: 14, weight: .semibold))
                Text("Tasks, alerts, and focus windows use this color.").captionStyle()
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listThemeSurface(.outer)
            .environment(\.listTheme, ListThemeTokens(colorHex: draftHex, colorScheme: effectiveScheme))

            if let error {
                Text(error).foregroundColor(.primaryRed).font(.system(size: 12))
                    .accessibilityAddTraits(.updatesFrequently)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                Button("Apply") {
                    Task {
                        do {
                            try await themes.apply(draftHex, to: listID, using: ReminderStore.shared)
                            onClose()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!editable || themes.applyingIDs.contains(listID))
            }
        }
        .padding(Spacing.lg)
        .frame(width: 320)
        .listTheme(listID)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            draftHex = themes.colorHex(for: listID) ?? "#5B8DEF"
            customColor = Color(hex: draftHex)
        }
    }

    @Environment(\.colorScheme) private var effectiveScheme
}
