import Foundation
import ActivityKit

/// Shows the open book on the Lock Screen and in the Dynamic Island.
final class LiveReading {
    static let shared = LiveReading()
    private var activity: Activity<ReadingActivityAttributes>?

    /// Clears sessions left over from a previous launch.
    func cleanUp() {
        Task {
            for old in Activity<ReadingActivityAttributes>.activities {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func handle(_ body: [String: Any]) {
        guard (body["on"] as? Bool) == true else { end(); return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = ReadingActivityAttributes.ContentState(
            chapter: body["chapter"] as? String ?? "",
            pct: (body["pct"] as? NSNumber)?.doubleValue ?? 0,
            listening: body["listening"] as? Bool ?? false,
            minutesToday: (body["today"] as? NSNumber)?.intValue ?? 0,
            goal: (body["goal"] as? NSNumber)?.intValue ?? 15
        )
        let title = body["title"] as? String ?? "Reading"
        if let current = activity, current.attributes.title == title, current.activityState == .active {
            Task { await current.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        end()
        let attributes = ReadingActivityAttributes(
            title: title,
            author: body["author"] as? String ?? "",
            startedAt: Date(),
            clothHex: body["cloth"] as? String ?? "#1c2a44"
        )
        activity = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil), pushType: nil)
    }

    func end() {
        guard let current = activity else { return }
        activity = nil
        Task { await current.end(nil, dismissalPolicy: .immediate) }
    }
}
