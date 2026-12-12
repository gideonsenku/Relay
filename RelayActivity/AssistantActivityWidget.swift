import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AssistantActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AssistantActivityAttributes.self) { context in
            status(context.state, attributes: context.attributes, isStale: context.isStale)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .widgetURL(destination(context.attributes))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    HStack {
                        Image(systemName: context.state.symbol)
                        if let title = context.attributes.conversationTitle {
                            Text(title).fontWeight(.semibold).privacySensitive()
                        }
                        Text(context.isStale && context.state.isRunning ? "等待更新" : context.state.title)
                            .foregroundStyle(.secondary)
                            .layoutPriority(1)
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                }
            } compactLeading: {
                Image(systemName: "sparkles")
            } compactTrailing: {
                Image(systemName: context.state.symbol)
            } minimal: {
                Image(systemName: context.state.symbol)
            }
            .widgetURL(destination(context.attributes))
        }
    }

    private func status(_ state: AssistantActivityStatus, attributes: AssistantActivityAttributes, isStale: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: state.symbol)
                .font(.title2)
                .frame(width: 34)
                .id(state.symbol)
                .transition(.opacity)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(attributes.conversationTitle ?? "新对话")
                        .font(.headline)
                        .lineLimit(1)
                        .privacySensitive()
                    if let step = state.step, step > 1 {
                        Text("第 \(step) 轮")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    Spacer(minLength: 4)
                    if let startedAt = attributes.startedAt, state.isRunning, !isStale {
                        Text(startedAt, style: .timer)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 78, alignment: .trailing)
                    }
                }
                Text(isStale && state.isRunning ? "等待更新" : state.title)
                    .font(.subheadline)
                    .lineLimit(2)
                    .contentTransition(.interpolate)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func destination(_ attributes: AssistantActivityAttributes) -> URL? {
        var url = URLComponents()
        url.scheme = "relay"
        url.host = "assistant"
        url.queryItems = [URLQueryItem(name: "conversation", value: attributes.conversationID.uuidString)]
        return url.url
    }
}
