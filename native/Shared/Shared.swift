import Foundation
import ActivityKit

/// Things the app and its widgets both need: where shared data lives and what it looks like.
enum DuoShared {
    static let appGroup = "group.com.teachtyteach.duoreader"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    static var coverURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("cover.jpg")
    }
}

/// What the widgets show: the current book and today's reading.
struct ReadingSnapshot: Codable {
    var bookID: String
    var title: String
    var author: String
    var pct: Double
    var minutesLeft: Int
    var todayMinutes: Int
    var goal: Int
    var streak: Int
    var clothHex: String
    var foilHex: String
    var hasCover: Bool
    var updated: Date

    static let empty = ReadingSnapshot(
        bookID: "", title: "Open a book", author: "", pct: 0, minutesLeft: 0,
        todayMinutes: 0, goal: 15, streak: 0, clothHex: "#1c2a44", foilHex: "#d6b06b",
        hasCover: false, updated: Date()
    )

    static func load() -> ReadingSnapshot? {
        guard let data = DuoShared.defaults.data(forKey: "snapshot") else { return nil }
        return try? JSONDecoder().decode(ReadingSnapshot.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            DuoShared.defaults.set(data, forKey: "snapshot")
        }
    }
}

/// The reading session shown on the Lock Screen and in the Dynamic Island.
struct ReadingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var chapter: String
        var pct: Double
        var listening: Bool
        var minutesToday: Int
        var goal: Int
    }

    var title: String
    var author: String
    var startedAt: Date
    var clothHex: String
}
