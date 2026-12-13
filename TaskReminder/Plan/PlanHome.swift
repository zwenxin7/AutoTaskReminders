import Combine
import SwiftUI

/// Suggestion settings, published so the Plan page updates when they change.
@MainActor
final class SuggestionSettingsStore: ObservableObject {
    static let shared = SuggestionSettingsStore()
    @Published var value: SuggestionSettings {
        didSet { if value != oldValue { value.save(defaults) } }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        value = SuggestionSettings.load(defaults)
    }
}

/// The sections of the home window.
enum PlanHomePage: String, CaseIterable, Identifiable {
    case plan = "Plan"
    case data = "Data"
    case settings = "Settings"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .plan: return "flag.checkered"
        case .data: return "chart.bar"
        case .settings: return "gearshape"
        }
    }
}

/// The home window: Plan, Data and Settings beside each other.
struct PlanHomeView: View {
    @ObservedObject var model: PlanWindowModel
    /// Shown on the Plan item: how many tasks are suggested to mark.
    var suggestionCount: Int = 0
    var plan: AnyView
    var data: AnyView
    var settings: AnyView

    var body: some View {
        HStack(spacing: 0) {
            PlanSidebar(page: $model.page, suggestionCount: suggestionCount)
            Group {
                switch model.page {
                case .plan: plan
                case .data: data
                case .settings: settings
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PlanStyle.page)
        .environment(\.colorScheme, .light)
    }
}

struct PlanSidebar: View {
    @Binding var page: PlanHomePage
    let suggestionCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("⚑").font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(PlanStyle.ink))
                Text("TaskReminder").font(.system(size: 14, weight: .bold))
            }
            .padding(.horizontal, 10).padding(.top, 34).padding(.bottom, 14)
            ForEach(PlanHomePage.allCases) { item in
                Button { page = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 16)
                        Text(item.rawValue)
                        Spacer()
                        if item == .plan, suggestionCount > 0 {
                            Text("\(suggestionCount)").font(.system(size: 11, weight: .semibold)).foregroundColor(.white)
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(Capsule().fill(PlanStyle.ink))
                                .help("\(suggestionCount) suggested to mark")
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(page == item ? PlanStyle.ink : PlanStyle.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(page == item ? Color.white : Color.clear)
                        .shadow(color: PlanStyle.ink.opacity(page == item ? 0.1 : 0), radius: 1, y: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character(String(PlanHomePage.allCases.firstIndex(of: item)! + 1))), modifiers: .command)
                .accessibilityLabel(item == .plan && suggestionCount > 0 ? "Plan, \(suggestionCount) suggested" : item.rawValue)
                .accessibilityAddTraits(page == item ? [.isButton, .isSelected] : .isButton)
            }
            Spacer()
            Text("Plan is the home window. Data and Settings sit next to it.")
                .font(.system(size: 11)).foregroundColor(PlanStyle.secondary).padding(10)
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(width: 210)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(hex: "#DDE4EB"))
        .overlay(alignment: .trailing) { Rectangle().fill(Color(hex: "#CFD8E1")).frame(width: 1) }
    }
}

/// The Suggestions settings group, in the Plan look.
struct SuggestionSettingsPanel: View {
    @ObservedObject var store: SuggestionSettingsStore

    var body: some View {
        PlanPanel {
            VStack(alignment: .leading, spacing: 0) {
                Text("Suggestions").font(PlanStyle.display(20)).padding(.bottom, 4)
                row("Suggest unmarked tasks due within", detail: "They show faintly under Must be done by, ready to mark.") {
                    chips(SuggestionSettings.dayChoices, selection: $store.value.days) { "\($0) day\($0 == 1 ? "" : "s")" }
                }
                row("Also suggest tasks new in Reminders", detail: "Added in the last two days.") {
                    Toggle("", isOn: $store.value.includesNew).toggleStyle(.switch).labelsHidden().tint(PlanStyle.ink)
                }
                row("At most", detail: nil) {
                    chips(SuggestionSettings.maximumChoices, selection: $store.value.maximum) { "\($0)" }
                }
                Text("Not now hides a suggestion until its date gets closer. Nothing here changes Reminders.")
                    .font(.system(size: 11)).foregroundColor(PlanStyle.secondary).padding(.top, 8)
            }
        }
    }

    private func row<Control: View>(_ title: String, detail: String?, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let detail { Text(detail).font(.system(size: 11)).foregroundColor(PlanStyle.secondary) }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(PlanStyle.hairline).frame(height: 0.5) }
    }

    private func chips(_ values: [Int], selection: Binding<Int>, title: @escaping (Int) -> String) -> some View {
        HStack(spacing: 6) {
            ForEach(values, id: \.self) { value in
                PlanChip(title: title(value), isOn: selection.wrappedValue == value) { selection.wrappedValue = value }
            }
        }
    }
}

/// The Settings page: Suggestions first, then the existing settings as they are.
struct PlanSettingsPage: View {
    @ObservedObject var suggestions: SuggestionSettingsStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changes apply right away").font(.system(size: 12)).foregroundColor(PlanStyle.secondary)
                    Text("Settings").font(PlanStyle.display(34))
                }
                SuggestionSettingsPanel(store: suggestions)
                PlanPanel { DashboardSettingsView() }
            }
            .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 24)
            .foregroundColor(PlanStyle.ink)
        }
    }
}

/// The Data page: the existing Data tab as it is.
struct PlanDataPage: View {
    var body: some View {
        ScrollView {
            AchievementsDashboardView()
                .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 24)
        }
    }
}
