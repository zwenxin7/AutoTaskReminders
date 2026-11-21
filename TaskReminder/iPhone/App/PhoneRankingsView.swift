#if os(iOS)
import SwiftUI

struct PhoneRankingsView: View {
    @State private var scope: Scope = .friends

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Leaderboard", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.menu)
                }

                ContentUnavailableView(
                    "No Rankings Yet",
                    systemImage: "chart.bar",
                    description: Text(scope.description)
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Rankings")
        }
    }
}

private extension PhoneRankingsView {
    enum Scope: CaseIterable {
        case friends
        case city
        case country
        case world
        case organizations

        var title: LocalizedStringKey {
            switch self {
            case .friends: "Friends"
            case .city: "City"
            case .country: "Country"
            case .world: "World"
            case .organizations: "Organizations"
            }
        }

        var description: LocalizedStringKey {
            switch self {
            case .friends: "This board will compare focus time with friends."
            case .city: "This board will compare focus time within a city."
            case .country: "This board will compare focus time within a country."
            case .world: "This board will compare focus time worldwide."
            case .organizations: "This board will compare focus time within an organization."
            }
        }
    }
}
#endif
