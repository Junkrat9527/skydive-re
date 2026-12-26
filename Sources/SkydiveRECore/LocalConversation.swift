import Foundation

/// 本地滚动多轮会话条目：仅文本，不保存截图（当前轮实时附带最新截图）。
public struct ConversationEntry: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public var role: Role
    public var kind: String
    public var text: String

    public init(role: Role, kind: String, text: String) {
        self.role = role
        self.kind = kind
        self.text = text
    }
}

/// 一轮执行的安全摘要：只保留动作类别/字符数、结果与用户可见回答，不保存模型原始命令全文或敏感参数。
public struct ConversationRoundSummary: Equatable, Sendable {
    public static let historicalScreenshotNote = "历史轮次未保留截图，无法回看当时画面；只能依据这些文字记录推断。"
    /// 执行结果摘要上限：重复动作批量（如数百条 key/wait）合并计数后再进入下一轮上下文，
    /// 避免截断成重复片段强化模型继续输出长串动作。
    public static let maxOutcomeSummaryChars = 520
    public var actions: [String]
    public var commandResult: String
    public var visibleAnswer: String

    public init(actions: [String] = [], commandResult: String = "", visibleAnswer: String = "") {
        self.actions = actions
        self.commandResult = commandResult
        self.visibleAnswer = visibleAnswer
    }

    public func render() -> String {
        var lines: [String] = []
        if !actions.isEmpty {
            lines.append("本轮已执行动作摘要：" + actions.joined(separator: "；"))
        } else {
            lines.append("本轮未执行界面动作。")
        }
        if !commandResult.isEmpty {
            lines.append("执行结果：" + Self.compactOutcomeSummary(commandResult))
        }
        if !visibleAnswer.isEmpty {
            lines.append("给用户的可见回答：" + visibleAnswer)
        }
        lines.append(Self.historicalScreenshotNote)
        return lines.joined(separator: "\n")
    }

    /// 合并重复的执行结果（保持首次出现顺序），限制长度但保留动作结果总数。
    public static func compactOutcomeSummary(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        let segments = cleaned
            .split(separator: "；", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard segments.count > 1 else {
            if cleaned.count <= maxOutcomeSummaryChars { return cleaned }
            return String(cleaned.prefix(maxOutcomeSummaryChars)) + "…"
        }
        var counts: [String: Int] = [:]
        var order: [String] = []
        for segment in segments {
            if counts[segment] == nil { order.append(segment) }
            counts[segment, default: 0] += 1
        }
        if order.count == segments.count && cleaned.count <= maxOutcomeSummaryChars {
            return cleaned
        }
        var parts: [String] = []
        var used = 0
        var included = 0
        let suffixBudget = 48
        for segment in order {
            let count = counts[segment] ?? 1
            let piece = count > 1 ? "\(segment) ×\(count)" : segment
            let separator = parts.isEmpty ? 0 : 1
            let isLast = included + count == segments.count
            let reserve = isLast ? 0 : suffixBudget
            if used + separator + piece.count > maxOutcomeSummaryChars - reserve { break }
            parts.append(piece)
            used += separator + piece.count
            included += count
        }
        var rendered = parts.joined(separator: "；")
        let omitted = segments.count - included
        if omitted > 0 {
            if !rendered.isEmpty { rendered += "；" }
            rendered += "其余 \(omitted) 条结果已省略（共 \(segments.count) 条动作结果）"
        } else if order.count < segments.count {
            rendered += "（共 \(segments.count) 条动作结果，重复结果已合并）"
        }
        return rendered
    }

    /// 动作摘要：不包含输入文本、绘制文字、剪贴板内容、笔记正文或完整命令参数。
    public static func safeActionSummary(_ action: Action) -> String {
        switch action {
        case .type(let text):
            return "输入文本（\(text.count) 字符）"
        case .drawText(_, _, let text, _, _), .drawTextStyled(_, _, let text, _, _, _, _, _):
            return "绘制屏幕文字（\(text.count) 字符）"
        case .noteWrite(_, let title, let body):
            return "写入笔记（\(title.count + body.count) 字符）"
        case .noteAppend(_, let text):
            return "追加笔记（\(text.count) 字符）"
        case .clipboardWrite(let text):
            return "写入剪贴板（\(text.count) 字符）"
        case .clipboardRead:
            return "读取剪贴板（内容不记入历史）"
        case .axSetValue(_, let value):
            return "设置控件文本（\(value.count) 字符）"
        case .drawPath(let points, _, _, _):
            return "绘制路径（\(points.count) 个点）"
        case .drawInk(_, let gesture, let points, _, _, _, let canvasID):
            return "墨迹 \(gesture ?? "stroke")（\(points.count) 个点，画布 \(canvasID ?? "当前")）"
        case .drawPlatter:
            return "绘制圆角玻璃底板"
        case .drawArc:
            return "绘制精确圆弧"
        case .drawAngle(let _, _, let degrees, _, _, _, _):
            return "绘制角度批注（\(Int(degrees.rounded()))°）"
        case .canvasOperation(let op, _, _, _, _, _, _):
            return "画布操作 \(op)"
        case .taskActivate:
            return "切换到任务队列任务"
        case .taskDismiss:
            return "关闭/取消任务队列任务"
        case .clearAnnotationsOn:
            return "清空指定画布"
        case .dragPath(let points, _):
            return "拖拽路径（\(points.count) 个点）"
        case .wait(let ms):
            return "等待 \(ms)ms"
        case .taskStopped:
            return "安全停止任务"
        case .done:
            return "结束本轮并输出回答"
        case .confirmAction:
            return "确认点击"
        case .key, .hold, .release, .holdMouse, .releaseMouse:
            return "按键/保持状态操作"
        case .inspect, .axQuery, .axActions:
            return "检查界面"
        default:
            return "界面动作 \(action.name)"
        }
    }

    /// 结果摘要：敏感文本动作只给结果类别；其余限制为单行短文本。
    public static func safeOutcomeSummary(for action: Action, outcome: ExecutionOutcome) -> String {
        let category: String
        switch outcome {
        case .executed: category = "已执行"
        case .blocked: category = "被阻止"
        case .failed: category = "失败"
        case .stopped: category = "已停止"
        case .dryRun: category = "仅预演"
        case .done: category = "完成"
        }
        let sensitive: Bool
        switch action {
        case .type, .drawText, .drawTextStyled, .clipboardRead, .clipboardWrite,
             .noteWrite, .noteAppend, .axSetValue, .noteRead, .inspect, .axQuery, .axActions:
            sensitive = true
        default:
            sensitive = false
        }
        if sensitive { return category }
        let detail: String
        switch outcome {
        case .executed(let text), .blocked(let text), .failed(let text),
             .stopped(let text), .dryRun(let text), .done(let text):
            detail = text
        }
        let singleLine = detail.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return category }
        let limited = singleLine.count > 120 ? String(singleLine.prefix(120)) + "…" : singleLine
        return "\(category)：\(limited)"
    }
}

/// 本地会话历史：按条数、单条字符与总字符裁剪，兼容旧 SessionHistory/检查点。
public struct LocalConversation: Equatable, Sendable {
    public let maxEntries: Int
    public let maxCharsPerEntry: Int
    public let maxTotalChars: Int
    public private(set) var entries: [ConversationEntry]

    public init(
        maxEntries: Int = 16,
        maxCharsPerEntry: Int = 1200,
        maxTotalChars: Int = 12000,
        entries: [ConversationEntry] = []
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxCharsPerEntry = max(8, maxCharsPerEntry)
        self.maxTotalChars = max(32, maxTotalChars)
        self.entries = []
        for entry in entries {
            append(entry.text, role: entry.role, kind: entry.kind)
        }
    }

    public mutating func importEntries(_ imported: [ConversationEntry]) {
        entries = []
        for entry in imported {
            append(entry.text, role: entry.role, kind: entry.kind)
        }
    }

    /// 兼容旧检查点的纯文本执行记录：合并成一条 user 背景信息。
    public mutating func importLegacyHistory(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        var trimmed = SessionHistory()
        for line in lines { trimmed.append(line) }
        guard !trimmed.promptText.isEmpty else { return }
        append("之前轮次的执行记录（旧检查点兼容，已裁剪）：\n" + trimmed.promptText, role: .user, kind: "legacy_history")
    }

    public mutating func append(_ rawText: String, role: ConversationEntry.Role, kind: String) {
        let cleaned = Self.clean(rawText, maxChars: maxCharsPerEntry)
        guard !cleaned.isEmpty else { return }
        entries.append(ConversationEntry(role: role, kind: kind, text: cleaned))
        trim()
    }

    public mutating func appendUserObservation(_ text: String, kind: String = "observation") {
        append(text, role: .user, kind: kind)
    }

    public mutating func appendAssistantOutput(_ text: String) {
        append(text, role: .assistant, kind: "assistant_output")
    }

    public mutating func appendCommandResult(_ text: String) {
        append(text, role: .user, kind: "command_result")
    }

    /// 每轮结束记录一条安全摘要（动作摘要 + 结果 + 可见回答），不重复原始命令全文。
    public mutating func appendRoundSummary(
        actions: [String],
        commandResult: String = "",
        visibleAnswer: String = "",
        role: ConversationEntry.Role = .assistant
    ) {
        let summary = ConversationRoundSummary(actions: actions, commandResult: commandResult, visibleAnswer: visibleAnswer)
        append(summary.render(), role: role, kind: "round_summary")
    }

    public var prompts: [String] {
        entries.map { "\($0.role.rawValue)(\($0.kind)): \($0.text)" }
    }

    /// 供 /v1/chat/completions 使用的历史消息（全为纯文本；当前轮截图由调用方单独附在最后一条）。
    /// 多轮历史统一以 user 参考消息发送，不保留 assistant 角色：实测部分 OpenAI 兼容上游模型在历史里出现
    /// assistant 摘要轮次后容易只返回 reasoning、content 为空（finish_reason=stop）；统一为 user 可保留
    /// 全部历史文本与顺序，同时避免该 reasoning-only 空回复。
    public func messagesPayload() -> [[String: Any]] {
        entries.map { entry in
            ["role": "user", "content": entry.text]
        }
    }

    private mutating func trim() {
        while entries.count > maxEntries {
            entries.removeFirst()
        }
        while totalChars > maxTotalChars && entries.count > 1 {
            entries.removeFirst()
        }
        if totalChars > maxTotalChars, var last = entries.popLast() {
            let overflow = totalChars - maxTotalChars
            let allowed = max(40, last.text.count - overflow)
            last.text = String(last.text.prefix(allowed)) + "…"
            entries.append(last)
        }
    }

    private var totalChars: Int {
        entries.reduce(0) { $0 + $1.text.count }
    }

    private static func clean(_ raw: String, maxChars: Int) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if text.count > maxChars {
            text = String(text.prefix(maxChars)) + "…"
        }
        return text
    }
}
