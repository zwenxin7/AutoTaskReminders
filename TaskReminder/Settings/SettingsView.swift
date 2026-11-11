import SwiftUI

/// Keep the legacy settings entry consistent with Dashboard's Settings tab.
struct SettingsView: View {
    var body: some View {
        ScrollView { DashboardSettingsView().padding(16) }
            .frame(minWidth: 540, minHeight: 450)
            .background(WorkspaceSurface(kind: .window))
            .workspaceAppearance()
    }
}
