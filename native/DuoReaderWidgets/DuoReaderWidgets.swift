import WidgetKit
import SwiftUI

@main
struct DuoReaderWidgets: WidgetBundle {
    var body: some Widget {
        CurrentBookWidget()
        GoalWidget()
        ReadingLiveActivity()
    }
}

// MARK: Shared look

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }

    static let walnut = Color(red: 0.07, green: 0.05, blue: 0.035)
    static let vellum = Color(red: 0.94, green: 0.90, blue: 0.83)
    static let dust = Color(red: 0.64, green: 0.57, blue: 0.46)
    static let foil = Color(red: 0.84, green: 0.69, blue: 0.42)
}

let foilGradient = LinearGradient(
    colors: [Color(red: 0.96, green: 0.86, blue: 0.64), Color(red: 0.85, green: 0.70, blue: 0.42), Color(red: 0.66, green: 0.49, blue: 0.23)],
    startPoint: .top, endPoint: .bottom
)

struct LampBackground: View {
    var body: some View {
        ZStack {
            Color.walnut
            RadialGradient(colors: [Color(red: 1, green: 0.76, blue: 0.48).opacity(0.22), .clear],
                           center: .top, startRadius: 0, endRadius: 220)
        }
    }
}

/// The book's real cover if the app saved one, otherwise a cloth binding with foil type.
struct CoverView: View {
    let snap: ReadingSnapshot

    var body: some View {
        Group {
            if snap.hasCover, let url = DuoShared.coverURL, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color(hex: snap.clothHex).opacity(0.85), Color(hex: snap.clothHex)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    RoundedRectangle(cornerRadius: 1).stroke(Color(hex: snap.foilHex).opacity(0.5), lineWidth: 0.6).padding(5)
                    Text(snap.title)
                        .font(.system(size: 11, weight: .semibold, design: .serif))
                        .foregroundStyle(Color(hex: snap.foilHex))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.6)
                        .padding(8)
                }
            }
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 4, topTrailingRadius: 4))
        .shadow(color: .black.opacity(0.6), radius: 6, x: 2, y: 4)
    }
}

struct ProgressRule: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.vellum.opacity(0.14))
                Capsule().fill(foilGradient).frame(width: max(2, geo.size.width * min(1, value)))
            }
        }
        .frame(height: 3)
    }
}

func timeLeft(_ minutes: Int) -> String {
    if minutes < 60 { return "\(max(1, minutes)) min left" }
    let h = minutes / 60, m = minutes % 60
    return m == 0 ? "\(h) h left" : "\(h) h \(m) min left"
}

// MARK: Timeline

struct ReadingEntry: TimelineEntry {
    let date: Date
    let snap: ReadingSnapshot
}

struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReadingEntry {
        ReadingEntry(date: Date(), snap: ReadingSnapshot(
            bookID: "x", title: "The Adventures of Sherlock Holmes", author: "Arthur Conan Doyle",
            pct: 0.42, minutesLeft: 210, todayMinutes: 9, goal: 15, streak: 4,
            clothHex: "#26221f", foilHex: "#cfa862", hasCover: false, updated: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        completion(ReadingEntry(date: Date(), snap: ReadingSnapshot.load() ?? placeholder(in: context).snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        var snap = ReadingSnapshot.load() ?? .empty
        // A new day starts the goal over.
        if !Calendar.current.isDateInToday(snap.updated) { snap.todayMinutes = 0 }
        let midnight = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400 + 60)
        completion(Timeline(entries: [ReadingEntry(date: Date(), snap: snap)], policy: .after(midnight)))
    }
}

// MARK: Current book

struct CurrentBookWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CurrentBook", provider: ReadingProvider()) { entry in
            CurrentBookView(snap: entry.snap)
                .widgetURL(URL(string: "duoreader://continue"))
                .containerBackground(for: .widget) { LampBackground() }
        }
        .configurationDisplayName("Current Book")
        .description("Your book, how far you are, and today’s reading.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct CurrentBookView: View {
    @Environment(\.widgetFamily) var family
    let snap: ReadingSnapshot

    var body: some View {
        switch family {
        case .accessoryInline:
            Text("\(Int(snap.pct * 100))% · \(snap.title)")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                Text(snap.title).font(.system(.headline, design: .serif)).lineLimit(1)
                Text(snap.pct > 0 ? "\(Int(snap.pct * 100))% read, \(timeLeft(snap.minutesLeft))" : "Ready to start")
                    .font(.caption).lineLimit(1)
                Gauge(value: min(1, snap.pct)) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity)
            }
        case .systemSmall:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom) {
                    CoverView(snap: snap).frame(height: 78)
                    Spacer(minLength: 0)
                    GoalRing(snap: snap).frame(width: 34, height: 34)
                }
                Spacer(minLength: 0)
                Text(snap.title).font(.system(size: 14, weight: .semibold, design: .serif))
                    .foregroundStyle(Color.vellum).lineLimit(2)
                ProgressRule(value: snap.pct)
            }
        default:
            HStack(spacing: 14) {
                CoverView(snap: snap)
                VStack(alignment: .leading, spacing: 5) {
                    Text(snap.title).font(.system(size: 18, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.vellum).lineLimit(2)
                    if !snap.author.isEmpty {
                        Text(snap.author).font(.system(size: 13, design: .serif)).italic()
                            .foregroundStyle(Color.dust).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    ProgressRule(value: snap.pct)
                    HStack {
                        Text(snap.pct > 0 ? "\(Int(snap.pct * 100))% read, \(timeLeft(snap.minutesLeft))" : "Ready to start")
                            .font(.caption2).foregroundStyle(Color.dust)
                        Spacer()
                        Text("\(snap.todayMinutes) of \(snap.goal) min today")
                            .font(.caption2.weight(.semibold)).foregroundStyle(Color.foil)
                    }
                }
            }
        }
    }
}

// MARK: Daily goal

struct GoalRing: View {
    let snap: ReadingSnapshot
    var body: some View {
        let frac = snap.goal > 0 ? min(1, Double(snap.todayMinutes) / Double(snap.goal)) : 0
        ZStack {
            Circle().stroke(Color.vellum.opacity(0.12), lineWidth: 4)
            Circle().trim(from: 0, to: frac).stroke(foilGradient, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(snap.todayMinutes)").font(.system(size: 12, weight: .bold, design: .serif)).foregroundStyle(Color.vellum)
        }
    }
}

struct GoalWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DailyGoal", provider: ReadingProvider()) { entry in
            GoalView(snap: entry.snap)
                .widgetURL(URL(string: "duoreader://continue"))
                .containerBackground(for: .widget) { LampBackground() }
        }
        .configurationDisplayName("Daily Goal")
        .description("Minutes read today and your streak.")
        .supportedFamilies([.accessoryCircular, .systemSmall])
    }
}

struct GoalView: View {
    @Environment(\.widgetFamily) var family
    let snap: ReadingSnapshot

    var body: some View {
        let frac = snap.goal > 0 ? min(1, Double(snap.todayMinutes) / Double(snap.goal)) : 0
        if family == .accessoryCircular {
            Gauge(value: frac) {
                Image(systemName: "book.closed.fill")
            } currentValueLabel: {
                Text("\(snap.todayMinutes)")
            }
            .gaugeStyle(.accessoryCircularCapacity)
        } else {
            VStack(spacing: 10) {
                ZStack {
                    Circle().stroke(Color.vellum.opacity(0.12), lineWidth: 9)
                    Circle().trim(from: 0, to: frac).stroke(foilGradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(snap.todayMinutes)").font(.system(size: 30, weight: .semibold, design: .serif)).foregroundStyle(Color.vellum)
                        Text("of \(snap.goal) min").font(.caption2).foregroundStyle(Color.dust)
                    }
                }
                Text(snap.streak > 0 ? "\(snap.streak)-day streak" : (frac >= 1 ? "Goal met" : "Read today"))
                    .font(.system(size: 13, design: .serif)).italic().foregroundStyle(Color.foil)
            }
        }
    }
}
