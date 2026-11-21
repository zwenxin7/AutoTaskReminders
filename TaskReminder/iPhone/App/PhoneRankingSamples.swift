import Foundation

enum PhoneRankingSamples {
    struct Entry: Identifiable {
        let rank: Int
        let name: String?
        let minutes: Int

        var id: Int { rank }
        var isViewer: Bool { name == nil }
    }

    struct Group: Identifiable {
        let name: String
        let entries: [Entry]

        var id: String { name }
    }

    private static let viewerMinutes = 290

    static let friends = [
        Entry(rank: 1, name: "Maya Chen", minutes: 464),
        Entry(rank: 2, name: "Noah Wilson", minutes: 390),
        Entry(rank: 3, name: "Leah Park", minutes: 325),
        Entry(rank: 4, name: nil, minutes: viewerMinutes),
        Entry(rank: 5, name: "Sam Patel", minutes: 232),
    ]
    static let city = [
        Entry(rank: 1, name: "Avery Bell", minutes: 676),
        Entry(rank: 2, name: "Jordan Lee", minutes: 621),
        Entry(rank: 3, name: "Ellis Reed", minutes: 578),
        Entry(rank: 4, name: "Morgan Diaz", minutes: 557),
        Entry(rank: 42, name: nil, minutes: viewerMinutes),
    ]
    static let country = [
        Entry(rank: 1, name: "Riley Stone", minutes: 890),
        Entry(rank: 2, name: "Jamie Lin", minutes: 861),
        Entry(rank: 3, name: "Charlie Brooks", minutes: 804),
        Entry(rank: 4, name: "Taylor James", minutes: 767),
        Entry(rank: 812, name: nil, minutes: viewerMinutes),
    ]
    static let world = [
        Entry(rank: 1, name: "Emi Tanaka", minutes: 980),
        Entry(rank: 2, name: "Mateo Silva", minutes: 939),
        Entry(rank: 3, name: "Amina Hassan", minutes: 907),
        Entry(rank: 4, name: "Amélie Laurent", minutes: 872),
        Entry(rank: 2_406, name: nil, minutes: viewerMinutes),
    ]
    static let initialGroup = Group(name: "Study Club", entries: [
        Entry(rank: 1, name: "Olivia Yang", minutes: 396),
        Entry(rank: 2, name: "Max Rivera", minutes: 338),
        Entry(rank: 3, name: nil, minutes: viewerMinutes),
        Entry(rank: 4, name: "Nina Singh", minutes: 255),
        Entry(rank: 5, name: "Ivy Ahmed", minutes: 222),
    ])

    static let groups: [Group] = {
        let names = [
            "Algorithm Lab", "Book Club", "Campus Volunteers", "Data Science Society",
            "Design Circle", "Economics Study Group", "Film Society", "Language Exchange",
            "Library Writing Group", "Math Circle", "Music Collective", "Photography Club",
            "Research Lab", "Robotics Team", "Weekend Writers",
        ]
        let participants = [
            "Jules Kim", "Ian Foster", "Lena Shah", "Luca Martin", "Priya Rao",
            "Alex Carter", "Mina Scott", "Owen Grant", "Nina Singh", "Ivy Ahmed",
        ]
        let otherGroups = names.enumerated().map { index, name in
            let viewerRank = 2 + index % 4
            let entries = (1...5).map { rank in
                if rank == viewerRank {
                    return Entry(rank: rank, name: nil, minutes: viewerMinutes)
                }
                let participant = participants[(index * 3 + rank - 1) % participants.count]
                let minutesBeforeRank = rank < viewerRank ? 460 : viewerMinutes
                return Entry(rank: rank, name: participant, minutes: minutesBeforeRank - 19 * rank + index)
            }
            return Group(name: name, entries: entries)
        }
        return (otherGroups + [initialGroup]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    static func matchingGroups(query: String, selectedGroupID: Group.ID) -> [Group] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var matches = term.isEmpty ? groups : groups.filter { $0.name.localizedStandardContains(term) }
        if let selectedIndex = matches.firstIndex(where: { $0.id == selectedGroupID }) {
            let selected = matches.remove(at: selectedIndex)
            matches.insert(selected, at: 0)
        }
        return matches
    }
}
