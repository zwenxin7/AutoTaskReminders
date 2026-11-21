#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct FocusWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PhoneFocusAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: "timer").foregroundStyle(Color.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.attributes.title).font(.headline).lineLimit(2).privacySensitive()
                    Text(context.state.ends == nil ? "Paused" : context.isStale ? "Time’s up" : "Focusing")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                countdown(context, alignment: .trailing).font(.title2.weight(.semibold))
            }
            .padding()
            .widgetURL(context.attributes.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "timer").foregroundStyle(Color.blue)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context, alignment: .trailing).font(.headline)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.attributes.title).lineLimit(1).privacySensitive()
                }
            } compactLeading: {
                Image(systemName: "timer").foregroundStyle(Color.blue)
            } compactTrailing: {
                countdown(context, alignment: .trailing).frame(maxWidth: 46)
            } minimal: {
                Image(systemName: "timer")
            }
            .widgetURL(context.attributes.url)
        }
    }

    private func countdown(_ context: ActivityViewContext<PhoneFocusAttributes>, alignment: Alignment) -> some View {
        Group {
            if !context.isStale, let start = context.state.begins, let end = context.state.ends, start <= end {
                Text(timerInterval: start...end, countsDown: true, showsHours: true).multilineTextAlignment(.trailing)
            } else {
                let remaining = context.isStale ? 0 : context.state.remaining
                Text(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))))
            }
        }
        .monospacedDigit()
        .contentTransition(.numericText(countsDown: true))
    }
}
#endif
