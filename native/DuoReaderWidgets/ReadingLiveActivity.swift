import ActivityKit
import WidgetKit
import SwiftUI

/// Lock Screen and Dynamic Island while a book is open or being read aloud.
struct ReadingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReadingActivityAttributes.self) { context in
            LockScreenReading(context: context)
                .activityBackgroundTint(Color.walnut)
                .activitySystemActionForegroundColor(Color.vellum)
                .widgetURL(URL(string: "duoreader://continue"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.listening ? "headphones" : "book.fill")
                        .font(.title3).foregroundStyle(Color.foil).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                        .font(.system(.body, design: .serif).monospacedDigit())
                        .foregroundStyle(Color.vellum)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 70)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.title)
                        .font(.system(size: 15, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.vellum).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressRule(value: context.state.pct)
                        HStack {
                            Text(context.state.chapter).lineLimit(1)
                            Spacer()
                            Text("\(Int(context.state.pct * 100))%")
                        }
                        .font(.caption).foregroundStyle(Color.dust)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: context.state.listening ? "headphones" : "book.fill").foregroundStyle(Color.foil)
            } compactTrailing: {
                Text("\(Int(context.state.pct * 100))%").font(.caption.weight(.semibold)).foregroundStyle(Color.vellum)
            } minimal: {
                Image(systemName: context.state.listening ? "headphones" : "book.fill").foregroundStyle(Color.foil)
            }
            .keylineTint(Color.foil)
        }
    }
}

struct LockScreenReading: View {
    let context: ActivityViewContext<ReadingActivityAttributes>

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color(hex: context.attributes.clothHex).opacity(0.8), Color(hex: context.attributes.clothHex)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Image(systemName: context.state.listening ? "headphones" : "book.closed").foregroundStyle(Color.foil))
                .frame(width: 44, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(context.attributes.title).font(.system(size: 16, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.vellum).lineLimit(1)
                    Spacer()
                    Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                        .font(.system(.subheadline, design: .serif).monospacedDigit())
                        .foregroundStyle(Color.foil)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                }
                Text(context.state.listening ? "Listening · \(context.state.chapter)" : context.state.chapter)
                    .font(.caption).foregroundStyle(Color.dust).lineLimit(1)
                ProgressRule(value: context.state.pct).padding(.top, 2)
                Text("\(Int(context.state.pct * 100))% of the book. \(context.state.minutesToday) of \(context.state.goal) min today.")
                    .font(.caption2).foregroundStyle(Color.dust)
            }
        }
        .padding(16)
    }
}
