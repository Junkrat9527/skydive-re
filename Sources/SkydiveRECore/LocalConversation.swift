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
        // 只读动作保留脱敏后的单行摘要（不再仅给类别）；写动作仍只保留类别。
        if ReadOnlyResultFormatter.isReadOnlyAction(action) {
            let redacted = ReadOnlyResultFormatter.redactSecrets(ReadOnlyResultFormatter.detail(from: outcome))
            let singleLine = redacted
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !singleLine.isEmpty else { return category }
            let limited = singleLine.count > 120 ? String(singleLine.prefix(119)) + "…" : singleLine
            return "\(category)：\(limited)"
        }
        let sensitive: Bool
        switch action {
        case .type, .drawText, .drawTextStyled, .clipboardWrite,
             .noteWrite, .noteAppend, .axSetValue:
            sensitive = true
        default:
            sensitive = false
        }
        if sensitive { return category }
        let detail = ReadOnlyResultFormatter.detail(from: outcome)
        let singleLine = detail.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return category }
        let limited = singleLine.count > 120 ? String(singleLine.prefix(120)) + "…" : singleLine
        return "\(category)：\(limited)"
    }
}

/// 只读动作结果观测：供下一轮模型上下文与历史摘要使用（已脱敏、转义、限长）。
public struct CommandResultObservation: Equatable, Sendable {
    public let actionName: String
    public let ok: Bool
    public let summary: String
    public let originalLength: Int
    public let truncated: Bool

    public init(
        actionName: String,
        ok: Bool,
        summary: String,
        originalLength: Int,
        truncated: Bool
    ) {
        self.actionName = actionName
        self.ok = ok
        self.summary = summary
        self.originalLength = originalLength
        self.truncated = truncated
    }

    public func render() -> String {
        let okText = ok ? "true" : "false"
        let truncatedText = truncated ? "true" : "false"
        return "command_result action=\(actionName) ok=\(okText) truncated=\(truncatedText)；summary=\(summary)"
    }
}

/// 只读动作结果格式化：凭据脱敏 → 控制字符转义 → 截断 800。
public enum ReadOnlyResultFormatter {
    public static let maxSummaryChars = 800
    public static let readOnlyActionNames: [String] = [
        "inspect", "ax_query", "ax_actions", "clipboard_read", "note_read"
    ]

    public static func isReadOnlyAction(_ action: Action) -> Bool {
        switch action {
        case .inspect, .axQuery, .axActions, .clipboardRead, .noteRead:
            return true
        default:
            return false
        }
    }

    public static func actionName(for action: Action) -> String {
        switch action {
        case .inspect: return "inspect"
        case .axQuery: return "ax_query"
        case .axActions: return "ax_actions"
        case .clipboardRead: return "clipboard_read"
        case .noteRead: return "note_read"
        default: return action.name
        }
    }

    public static func detail(from outcome: ExecutionOutcome) -> String {
        switch outcome {
        case .executed(let text), .blocked(let text), .failed(let text),
             .stopped(let text), .dryRun(let text), .done(let text):
            return text
        }
    }

    public static func observe(action: Action, outcome: ExecutionOutcome) -> CommandResultObservation {
        let name = actionName(for: action)
        let detail = detail(from: outcome)
        let originalLength = detail.count
        let redacted = redactSecrets(detail)
        let escaped = escapeControlCharacters(redacted)
        let (summary, truncated) = truncateSummary(escaped, maxChars: maxSummaryChars)
        let ok: Bool
        if case .executed = outcome { ok = true } else { ok = false }
        return CommandResultObservation(
            actionName: name,
            ok: ok,
            summary: summary,
            originalLength: originalLength,
            truncated: truncated
        )
    }

    public static func truncateSummary(_ escaped: String, maxChars: Int = maxSummaryChars) -> (text: String, truncated: Bool) {
        let budget = max(1, maxChars)
        guard escaped.count > budget else { return (escaped, false) }
        return (String(escaped.prefix(budget - 1)) + "…", true)
    }

    /// 规则顺序：① 键值 → ② Bearer/Basic → ③ 常见 token 前缀/JWT → ④ URL 查询参数。
    public static func redactSecrets(_ raw: String) -> String {
        var text = raw
        // ①a 授权/会话头类键值：整段值（可能含 Bearer/Basic 多词）替换为 [REDACTED]。
        text = replace(
            pattern: #"(?<![A-Za-z0-9_-])(authorization|proxy[_-]?authorization|set[_-]?cookie|cookie)(\s*[:=]\s*)("[^"\n]*"|'[^'\n]*'|[^\n]+)"#,
            in: text,
            with: "$1$2[REDACTED]"
        )
        // ①b 常规键值：支持 api_key/apiKey/access_token/token/password 等，: 或 =，大小写不敏感。
        text = replace(
            pattern: #"(?<![A-Za-z0-9_])(api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|token|secret|password|passwd|pwd)(?![A-Za-z0-9_])(\s*[:=]\s*)("[^"\n]*"|'[^'\n]*'|(?:Bearer|Basic)\s+[^\s,;&"']+|[^\s,;&"']+)"#,
            in: text,
            with: "$1$2[REDACTED]"
        )
        // ② Bearer <token> / Basic <b64>。
        text = replace(
            pattern: #"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}"#,
            in: text,
            with: "$1 [REDACTED]"
        )
        // ③ 常见 token 前缀与 JWT。
        text = replace(pattern: #"\bsk-[A-Za-z0-9._-]{12,}"#, in: text, with: "[REDACTED]")
        text = replace(pattern: #"\bghp_[A-Za-z0-9]{20,}"#, in: text, with: "[REDACTED]")
        text = replace(pattern: #"\bxox[baprs]-[A-Za-z0-9-]{10,}"#, in: text, with: "[REDACTED]")
        text = replace(pattern: #"\bAKIA[0-9A-Z]{16}\b"#, in: text, with: "[REDACTED]")
        text = replace(
            pattern: #"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"#,
            in: text,
            with: "[REDACTED]"
        )
        // ④ URL 查询参数值。
        text = replace(
            pattern: #"([?&](?:token|api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|password|passwd|pwd|secret)=)([^&\s#]+)"#,
            in: text,
            with: "$1[REDACTED]"
        )
        return text
    }

    public static func escapeControlCharacters(_ raw: String) -> String {
        var output = String()
        output.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x0A:
                output += "\\n"
            case 0x0D:
                output += "\\r"
            case 0x09:
                output += "\\t"
            case 0x00..<0x20:
                output += String(format: "\\u00%02X", scalar.value)
            default:
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func replace(pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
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
