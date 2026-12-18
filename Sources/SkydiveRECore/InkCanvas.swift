import Foundation
import AppKit
import CoreGraphics

/// 笔触工具：钢笔/荧光笔/橡皮行为（clean-room 公开 API 自绘）。
public enum InkTool: String, Codable, CaseIterable, Sendable {
    case pen
    case highlighter
    case eraser
}

public struct InkPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var pressure: Double
    public var time: Double

    public init(x: Double, y: Double, pressure: Double = 0.5, time: Double = 0) {
        self.x = x
        self.y = y
        self.pressure = max(0, min(1, pressure))
        self.time = max(0, time)
    }

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

public struct InkStroke: Codable, Equatable, Sendable {
    public var id: UUID
    public var tool: InkTool
    public var color: String
    public var width: Double
    public var points: [InkPoint]
    public var createdAt: Double

    public init(id: UUID = UUID(), tool: InkTool = .pen, color: String = "cyan", width: Double = 4, points: [InkPoint] = [], createdAt: Double = 0) {
        self.id = id
        self.tool = tool
        self.color = color
        self.width = max(0.5, min(64, width))
        self.points = points
        self.createdAt = max(0, createdAt)
    }

    private enum CodingKeys: String, CodingKey { case id, tool, color, width, points, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        tool = (try? c.decodeIfPresent(InkTool.self, forKey: .tool)) ?? .pen
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? "cyan"
        let rawWidth = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 4
        width = max(0.5, min(64, rawWidth.isFinite ? rawWidth : 4))
        points = (try? c.decodeIfPresent([InkPoint].self, forKey: .points)) ?? []
        let rawCreated = (try? c.decodeIfPresent(Double.self, forKey: .createdAt)) ?? 0
        createdAt = max(0, rawCreated.isFinite ? rawCreated : 0)
    }

    public var duration: Double {
        guard let first = points.first?.time, let last = points.last?.time else { return 0 }
        return max(0, last - first)
    }

    public var isEraser: Bool { tool == .eraser }
}

/// 记录、序列化与回放的墨迹文档；与视图解耦便于离线自测。
public struct InkDocument: Codable, Equatable, Sendable {
    public var version: Int
    public var strokes: [InkStroke]

    public init(version: Int = 1, strokes: [InkStroke] = []) {
        self.version = version
        self.strokes = strokes
    }

    public var isEmpty: Bool { strokes.isEmpty }
    public var totalDuration: Double { strokes.map(\.duration).reduce(0, +) }
    public var pointCount: Int { strokes.reduce(0) { $0 + $1.points.count } }

    public mutating func add(_ stroke: InkStroke) {
        guard !stroke.points.isEmpty else { return }
        if stroke.isEraser {
            eraseStrokes(near: stroke.points, radius: max(8, stroke.width * 2))
        } else {
            strokes.append(stroke)
        }
    }

    /// 橡皮按路径附近命中删除已有笔触（简单、确定性的公开算法）。
    public mutating func eraseStrokes(near points: [InkPoint], radius: Double) {
        guard !points.isEmpty else { return }
        let r2 = radius * radius
        strokes.removeAll { stroke in
            stroke.points.contains { p in
                points.contains { q in
                    let dx = p.x - q.x, dy = p.y - q.y
                    return dx * dx + dy * dy <= r2
                }
            }
        }
    }

    public mutating func clear() {
        strokes.removeAll()
    }

    public var timelineStepCount: Int { strokes.count }

    /// 逐步显示：返回前 step 条笔触（step 从 0 开始，0 表示尚未显示）。
    public func strokes(atStep step: Int) -> [InkStroke] {
        let count = max(0, min(strokes.count, step))
        return Array(strokes.prefix(count))
    }

    public func replayProgress(atStep step: Int) -> Double {
        guard !strokes.isEmpty else { return 1 }
        return Double(max(0, min(strokes.count, step))) / Double(strokes.count)
    }

    @discardableResult
    public mutating func removeStroke(id: UUID) -> Bool {
        let before = strokes.count
        strokes.removeAll { $0.id == id }
        return strokes.count != before
    }

    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decoded(from data: Data) -> InkDocument? {
        try? JSONDecoder().decode(InkDocument.self, from: data)
    }

    /// 按时间回放：返回 elapsed 秒时应显示的笔触及已绘制点数。
    public func strokes(at elapsed: Double) -> [InkStroke] {
        guard elapsed > 0 else { return [] }
        var result: [InkStroke] = []
        var offset = 0.0
        for stroke in strokes {
            let d = max(stroke.duration, 0.01)
            let local = elapsed - offset
            if local < 0 { break }
            if local >= d {
                result.append(stroke)
            } else if let first = stroke.points.first?.time {
                let partial = stroke.points.filter { $0.time - first <= local }
                if !partial.isEmpty {
                    var s = stroke
                    s.points = partial
                    result.append(s)
                }
            }
            offset += d
        }
        return result
    }

    /// 在 CGContext 中渲染（坐标已按 cgBounds 平移）；支持墨迹阶段 progress（0...1）。
    public static func render(
        strokes: [InkStroke],
        in ctx: CGContext,
        origin: CGPoint,
        timelineProgress: Double? = nil
    ) {
        if let progress = timelineProgress {
            let doc = InkDocument(strokes: strokes)
            guard progress > 0 else { return }
            let elapsed = doc.totalDuration * min(1, max(0, progress))
            renderRaw(doc.strokes(at: elapsed), in: ctx, origin: origin)
            return
        }
        renderRaw(strokes, in: ctx, origin: origin)
    }

    private static func renderRaw(_ strokes: [InkStroke], in ctx: CGContext, origin: CGPoint) {
        for stroke in strokes where stroke.points.count >= 1 {
            let color = Self.color(stroke.color, alpha: stroke.tool == .highlighter ? 0.28 : 0.95)
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setFillColor(color.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let baseWidth = CGFloat(stroke.width) * (stroke.tool == .highlighter ? 2.2 : 1.0)
            let pts = stroke.points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
            if pts.count == 1 {
                let r = baseWidth / 2
                ctx.fillEllipse(in: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2))
            } else {
                // 逐段按压力调粗细（公开 CoreGraphics 路径）。
                for i in 1..<pts.count {
                    let p0 = pts[i - 1], p1 = pts[i]
                    let pressure = CGFloat((stroke.points[i - 1].pressure + stroke.points[i].pressure) / 2)
                    ctx.setLineWidth(max(0.75, baseWidth * (0.45 + pressure * 0.9)))
                    ctx.move(to: p0)
                    ctx.addLine(to: p1)
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }
    }

    private static func color(_ raw: String, alpha: CGFloat) -> NSColor {
        let base: NSColor
        switch raw.lowercased() {
        case "red": base = .systemRed
        case "green": base = .systemGreen
        case "blue": base = .systemBlue
        case "yellow": base = .systemYellow
        case "orange": base = .systemOrange
        case "magenta", "purple": base = .systemPurple
        case "white": base = .white
        case "black": base = .black
        default: base = NSColor(calibratedRed: 0.04, green: 0.78, blue: 0.91, alpha: 1)
        }
        return base.withAlphaComponent(alpha)
    }
}

// MARK: - 笔迹回放库（保存/列出/加载/删除/清空；纯 JSON 会话文件，不触碰屏幕/TCC）

public struct InkSession: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Double
    public var updatedAt: Double
    public var document: InkDocument

    public init(id: UUID = UUID(), name: String, createdAt: Double = Date().timeIntervalSince1970, updatedAt: Double = Date().timeIntervalSince1970, document: InkDocument = InkDocument()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.document = document
    }

    public var strokeCount: Int { document.strokes.count }
    public var pointCount: Int { document.pointCount }
    public var duration: Double { document.totalDuration }
}

/// 笔迹会话文件库：默认 `~/.local/share/skydive-re/ink/`，可用 `SKYDIVE_INK_DIR` 或显式目录隔离测试。
public final class InkLibrary {
    public let directory: String
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.ink-library")

    public init(directory: String? = nil, fileManager: FileManager = .default) {
        let env = ProcessInfo.processInfo.environment["SKYDIVE_INK_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var resolved = directory
            ?? (env.isEmpty ? (AppPaths.homeDirectory + "/.local/share/skydive-re/ink") : env)
        if directory == nil && env.isEmpty {
            LegacyDataMigration.migrateIfNeeded()
            resolved = LegacyDataMigration.readablePath(
                new: resolved,
                legacy: LegacyDataMigration.legacyDataPath("ink")
            )
        }
        self.directory = (resolved as NSString).expandingTildeInPath
        self.fileManager = fileManager
    }

    public static var defaultDirectory: String {
        let env = ProcessInfo.processInfo.environment["SKYDIVE_INK_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return env.isEmpty ? (AppPaths.homeDirectory + "/.local/share/skydive-re/ink") : env
    }

    private func fileURL(for id: UUID) -> URL {
        URL(fileURLWithPath: directory).appendingPathComponent("\(id.uuidString).json")
    }

    @discardableResult
    public func save(document: InkDocument, name: String? = nil, id: UUID? = nil) -> InkSession? {
        queue.sync {
            let now = Date().timeIntervalSince1970
            let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var session: InkSession
            if let id, let existing = loadUnlocked(id: id) {
                session = existing
                session.document = document
                session.updatedAt = now
                if !trimmed.isEmpty { session.name = trimmed }
            } else {
                let resolvedID = id ?? UUID()
                session = InkSession(
                    id: resolvedID,
                    name: trimmed.isEmpty ? "Ink \(Self.timestampString(Date(timeIntervalSince1970: now)))" : trimmed,
                    createdAt: now,
                    updatedAt: now,
                    document: document
                )
            }
            do {
                try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(session)
                try data.write(to: fileURL(for: session.id), options: .atomic)
                return session
            } catch {
                return nil
            }
        }
    }

    /// 列出全部合法会话（按更新时间倒序；损坏/非 JSON 文件跳过，不崩）。
    public func list() -> [InkSession] {
        queue.sync {
            guard let entries = try? fileManager.contentsOfDirectory(atPath: directory) else { return [] }
            var sessions: [InkSession] = []
            for entry in entries where entry.lowercased().hasSuffix(".json") {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(entry)
                guard let data = try? Data(contentsOf: url),
                      let session = try? JSONDecoder().decode(InkSession.self, from: data),
                      "\(session.id.uuidString).json".caseInsensitiveCompare(entry) == .orderedSame else {
                    continue
                }
                sessions.append(session)
            }
            return sessions.sorted { lhs, rhs in
                if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString < rhs.id.uuidString }
                return lhs.updatedAt > rhs.updatedAt
            }
        }
    }

    public func load(id: UUID) -> InkSession? {
        queue.sync { loadUnlocked(id: id) }
    }

    private func loadUnlocked(id: UUID) -> InkSession? {
        guard let data = try? Data(contentsOf: fileURL(for: id)),
              let session = try? JSONDecoder().decode(InkSession.self, from: data),
              session.id == id else {
            return nil
        }
        return session
    }

    @discardableResult
    public func delete(id: UUID) -> Bool {
        queue.sync {
            let url = fileURL(for: id)
            guard fileManager.fileExists(atPath: url.path) else { return false }
            do {
                try fileManager.removeItem(at: url)
                return true
            } catch {
                return false
            }
        }
    }

    /// 清空库目录中的会话 JSON；返回删除数量。
    @discardableResult
    public func clear() -> Int {
        queue.sync {
            guard let entries = try? fileManager.contentsOfDirectory(atPath: directory) else { return 0 }
            var removed = 0
            for entry in entries where entry.lowercased().hasSuffix(".json") {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(entry)
                if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
            }
            return removed
        }
    }

    private static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}
