#if os(iOS)
import SwiftUI

struct PhoneRankingsView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var scope: Scope = .friends
    @State private var group = PhoneRankingSamples.initialGroup
    @State private var showsSamples = false
    @State private var choosingGroup = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if typeSize.isAccessibilitySize {
                        scopePicker.pickerStyle(.menu)
                    } else {
                        scopePicker
                            .pickerStyle(.segmented)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                } footer: {
                    if showsSamples { Text("Sample data") }
                }

                if showsSamples {
                    if scope == .groups {
                        Section {
                            Button { choosingGroup = true } label: {
                                HStack {
                                    Text(group.name)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.footnote.weight(.semibold))
                                }
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Switch group")
                            .accessibilityValue(group.name)
                        }
                    }
                    Section {
                        ForEach(entries) { entry in
                            PhoneRankingRow(entry: entry)
                                .listRowBackground(entry.isViewer ? Color.accentColor.opacity(0.10) : nil)
                        }
                    } header: {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(scope.period)
                                Spacer(minLength: 8)
                                Text("Focus time")
                            }
                            VStack(alignment: .leading) {
                                Text(scope.period)
                                Text("Focus time")
                            }
                        }
                        .textCase(nil)
                    }
                } else {
                    Section {
                        ContentUnavailableView {
                            Label("Rankings Coming Later", systemImage: "trophy")
                        } description: {
                            Text(scope.description)
                        } actions: {
                            Button("Preview Rankings") { showsSamples = true }
                                .buttonStyle(.bordered)
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .navigationTitle("Rankings")
            .toolbar {
                if showsSamples {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showsSamples = false }
                            .accessibilityLabel("Close sample rankings")
                    }
                }
            }
            .sheet(isPresented: $choosingGroup) {
                PhoneRankingGroupPicker(selection: $group)
            }
        }
    }

    private var scopePicker: some View {
        Picker("Leaderboard", selection: $scope) {
            ForEach(Scope.allCases, id: \.self) { scope in
                Text(scope.title).tag(scope)
            }
        }
    }

    private var entries: [PhoneRankingSamples.Entry] {
        switch scope {
        case .friends: PhoneRankingSamples.friends
        case .city: PhoneRankingSamples.city
        case .country: PhoneRankingSamples.country
        case .world: PhoneRankingSamples.world
        case .groups: group.entries
        }
    }
}

private extension PhoneRankingsView {
    enum Scope: CaseIterable {
        case friends, city, country, world, groups

        var title: LocalizedStringKey {
            switch self {
            case .friends: "Friends"
            case .city: "City"
            case .country: "Country"
            case .world: "World"
            case .groups: "Groups"
            }
        }

        var period: LocalizedStringKey {
            switch self {
            case .friends, .groups: "This week"
            case .city: "Chapel Hill · This week"
            case .country: "United States · This week"
            case .world: "Worldwide · This week"
            }
        }

        var description: LocalizedStringKey {
            switch self {
            case .friends: "Compare your weekly focus time with friends."
            case .city: "Compare weekly focus time within a city."
            case .country: "Compare weekly focus time within a country."
            case .world: "Compare weekly focus time worldwide."
            case .groups: "Compare weekly focus time with members of a group you join."
            }
        }
    }
}

private struct PhoneRankingGroupPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: PhoneRankingSamples.Group
    @State private var query = ""

    var body: some View {
        let matches = PhoneRankingSamples.matchingGroups(query: query, selectedGroupID: selection.id)
        NavigationStack {
            List {
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(matches) { group in
                        Button {
                            selection = group
                            dismiss()
                        } label: {
                            HStack {
                                Text(group.name)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if group.id == selection.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(group.id == selection.id ? .isSelected : [])
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search groups")
            .navigationTitle("My Groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PhoneRankingRow: View {
    let entry: PhoneRankingSamples.Entry
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var rankWidth = 34

    var body: some View {
        LabeledContent {
            Text(Duration.seconds(entry.minutes * 60), format: .units(allowed: [.hours, .minutes], width: .narrow))
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .monospacedDigit()
        } label: {
            HStack(spacing: 8) {
                Text(entry.rank, format: .number)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(minWidth: rankWidth, alignment: .trailing)
                    .accessibilityLabel("Rank \(entry.rank)")
                if !typeSize.isAccessibilitySize {
                    Text(initials)
                        .font(.caption2.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .background(.quaternary, in: Circle())
                        .accessibilityHidden(true)
                }
                if let name = entry.name {
                    Text(name)
                } else {
                    Text("You").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                }
            }
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }

    private var initials: String {
        guard let name = entry.name else { return "Y" }
        return String(name.split(separator: " ").prefix(2).compactMap(\.first))
    }
}
#endif
