import Foundation

/// 会话历史裁剪：保留最近若干轮，限制单条与总字符数，避免 token 膨胀。
public struct SessionHistory: Equatable, Sendable {
    public let maxEntries: Int
    public let maxCharsPerEntry: Int
    public let maxTotalChars: Int
    public private(set) var entries: [String] = []

    public init(maxEntries: Int = 12, maxCharsPerEntry: Int = 400, maxTotalChars: Int = 4000) {
        self.maxEntries = max(1, maxEntries)
        self.maxCharsPerEntry = max(24, maxCharsPerEntry)
        self.maxTotalChars = max(200, maxTotalChars)
    }

    public var count: Int { entries.count }

    public mutating func append(_ entry: String) {
        let cleaned = entry
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        var value = cleaned
        if value.count > maxCharsPerEntry {
            value = String(value.prefix(maxCharsPerEntry - 1)) + "…"
        }
        entries.append(value)
        while entries.count > maxEntries {
            entries.removeFirst()
        }
        trimTotalChars()
    }

    private mutating func trimTotalChars() {
        while entries.count > 1 && totalChars > maxTotalChars {
            entries.removeFirst()
        }
        if entries.count == 1, entries[0].count > maxTotalChars {
            entries[0] = String(entries[0].prefix(max(1, maxTotalChars - 1))) + "…"
        }
    }

    public var totalChars: Int {
        entries.reduce(0) { $0 + $1.count }
    }

    public var promptText: String {
        entries.joined(separator: "\n")
    }
}
