#if os(iOS)
import ActivityKit
import Foundation

struct PhoneFocusAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let begins: Date?
        let ends: Date?
        let remaining: Int
    }

    let sessionID: UUID
    let title: String

    var url: URL? { URL(string: "taskreminderphone://focus/" + sessionID.uuidString) }
}
#endif
