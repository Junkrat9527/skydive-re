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

    public var prompts: [String] {
        entries.map { "\($0.role.rawValue)(\($0.kind)): \($0.text)" }
    }

    /// 供 /v1/chat/completions 使用的历史消息（全为纯文本；当前轮截图由调用方单独附在最后一条）。
    public func messagesPayload() -> [[String: Any]] {
        entries.map { entry in
            ["role": entry.role.rawValue, "content": entry.text]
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
