import Foundation

/// 运行中 steering FIFO 队列（线程安全）：多次语音/文本补充按到达顺序排队，不覆盖、不丢失。
public final class SteeringQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PendingSteeringItem] = []
    private let clock: () -> Date

    public init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return items.count
    }

    public var hasPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !items.isEmpty
    }

    public var lastText: String? {
        lock.lock()
        defer { lock.unlock() }
        return items.last?.text
    }

    @discardableResult
    public func enqueue(text: String, source: String = "voice", at date: Date? = nil) -> PendingSteeringItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = PendingSteeringItem(
            text: trimmed,
            queuedAt: date ?? clock(),
            source: source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "unknown" : source
        )
        lock.lock()
        items.append(item)
        lock.unlock()
        return item
    }

    /// 原子取出全部待注入项（FIFO，取出即清空，避免重复发送）。
    public func takeAll() -> [PendingSteeringItem] {
        lock.lock()
        defer { lock.unlock() }
        let taken = items
        items.removeAll()
        return taken
    }

    public func snapshot() -> [PendingSteeringItem] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    public func clear() {
        lock.lock()
        items.removeAll()
        lock.unlock()
    }

    public func replace(with newItems: [PendingSteeringItem]) {
        lock.lock()
        items = newItems.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        lock.unlock()
    }
}

/// steering 注入格式化：统一给模型 prompt、历史与审计带上来源与时间戳。
public enum SteeringInjection {
    public struct Result: Equatable, Sendable {
        public let prompt: String
        public let historyLines: [String]
        public let auditLines: [String]
        public let hasVoiceOrigin: Bool
    }

    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func build(items: [PendingSteeringItem], basePrompt: String) -> Result {
        var prompt = basePrompt
        var history: [String] = []
        var audit: [String] = []
        var hasVoice = false
        for item in items {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let source = item.source.isEmpty ? "unknown" : item.source
            if source == "voice" { hasVoice = true }
            let ts = timestamp(item.queuedAt)
            prompt += "\n\nUser steering while running [\(source) @ \(ts)]: \(text)"
            history.append("用户补充指令（\(source) @ \(ts)）：\(text)")
            audit.append("\(source) steering @ \(ts): \(text)")
        }
        return Result(prompt: prompt, historyLines: history, auditLines: audit, hasVoiceOrigin: hasVoice)
    }
}
