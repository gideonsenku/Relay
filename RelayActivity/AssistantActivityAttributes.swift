import Foundation
#if os(iOS)
import ActivityKit
#endif

enum AssistantActivityPhase: String, Codable, Hashable, Sendable {
    case connecting
    case thinking
    case generating
    case preparingTool
    case runningTool
    case analyzing
    case retrieving
    case remote
    case ready
    case waiting
    case approval
    case completed
    case stopped
    case failed
}

/// Keep every field except phase optional for existing activities and APNs updates.
struct AssistantActivityStatus: Codable, Hashable, Sendable {
    var phase: AssistantActivityPhase
    var step: Int?
    var toolTitle: String?
    var toolIcon: String?
    var characters: Int?

    var title: String {
        switch phase {
        case .connecting: return "正在连接模型"
        case .thinking: return "正在思考"
        case .generating:
            guard let characters, characters > 0 else { return "正在回复" }
            return "正在回复 · 已输出 \(characters) 字"
        case .preparingTool: return "准备\(toolTitle ?? "调用工具")"
        case .runningTool: return "正在\(toolTitle ?? "调用工具")"
        case .analyzing: return "正在分析工具结果"
        case .retrieving: return "正在接收后台回复"
        case .remote: return "等待模型服务返回"
        case .ready: return "模型已返回"
        case .waiting: return toolTitle.map { "请回到 Relay 继续\($0)" } ?? "等待回到 Relay"
        case .approval: return toolTitle.map { "等待确认 · \($0)" } ?? "等待确认"
        case .completed: return "已完成"
        case .stopped: return "已停止"
        case .failed: return "生成失败"
        }
    }

    var symbol: String {
        switch phase {
        case .connecting: return "antenna.radiowaves.left.and.right"
        case .thinking: return "brain"
        case .generating: return "text.bubble"
        case .preparingTool, .runningTool: return toolIcon ?? "wrench.and.screwdriver"
        case .analyzing: return "doc.text.magnifyingglass"
        case .retrieving, .remote: return "icloud.and.arrow.down"
        case .ready: return "bubble.left"
        case .waiting, .approval: return "hand.raised"
        case .completed: return "checkmark.circle.fill"
        case .stopped: return "stop.circle"
        case .failed: return "exclamationmark.circle"
        }
    }

    var isRunning: Bool {
        switch phase {
        case .waiting, .approval, .ready, .completed, .stopped, .failed: return false
        default: return true
        }
    }
}

/// Publish transitions immediately. A stream can deliver hundreds of chunks per
/// second, so only refresh the character count periodically, without a timer.
struct AssistantActivityProgress {
    private(set) var step = 1
    private(set) var last: AssistantActivityStatus?
    private var characters = 0
    private var lastUpdate = -TimeInterval.infinity

    mutating func beginStep(_ number: Int) {
        step = number
        characters = 0
    }

    mutating func update(_ phase: AssistantActivityPhase, toolTitle: String? = nil, toolIcon: String? = nil,
                         newCharacters: Int = 0, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> AssistantActivityStatus? {
        characters += newCharacters
        if let last, last.phase == phase, last.step == step, last.toolTitle == toolTitle {
            guard phase == .generating, characters != last.characters, now - lastUpdate >= 3 else { return nil }
        }
        let status = AssistantActivityStatus(phase: phase, step: step, toolTitle: toolTitle, toolIcon: toolIcon,
                                             characters: phase == .generating ? characters : nil)
        last = status
        lastUpdate = now
        return status
    }
}

#if os(iOS)
@available(iOS 16.2, *)
struct AssistantActivityAttributes: ActivityAttributes {
    typealias ContentState = AssistantActivityStatus

    var conversationID: UUID
    var turnID: UUID
    var startedAt: Date?
    // The title remains available when APNs supplies only a new phase.
    var conversationTitle: String?
}
#endif
