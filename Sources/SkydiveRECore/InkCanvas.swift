import Foundation
import AppKit
import CoreGraphics

/// 笔触工具：钢笔/荧光笔/橡皮行为（clean-room 公开 API 自绘）。
public enum InkTool: String, Codable, CaseIterable, Sendable {
    case pen
    case highlighter
    case eraser

    /// 兼容公开线索中的 pen2..pen7 / bg / selection / text1 等工具名（本地映射到现有三类）。
    public static func normalized(_ raw: String?) -> InkTool {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("pen") { return .pen }
        if value == "highlighter" || value == "bg" || value == "marker" { return .highlighter }
        if value == "eraser" { return .eraser }
        return .pen
    }
}

/// 公开墨迹手势线索：stroke/hold/lift/move/down/on/off/copy/cut/paste；
/// 本地补充 clear/undo/redo/erase/select 作为 clean-room 编辑语义。
public enum InkGesture: String, Codable, CaseIterable, Sendable {
    case stroke
    case hold
    case lift
    case move
    case down
    case on
    case off
    case copy
    case cut
    case paste
    case clear
    case undo
    case redo
    case erase
    case select

    public init?(raw: String?) {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        switch value {
        case "stroke", "draw", "paint": self = .stroke
        case "hold": self = .hold
        case "lift", "up": self = .lift
        case "move": self = .move
        case "down": self = .down
        case "on": self = .on
        case "off": self = .off
        case "copy": self = .copy
        case "cut": self = .cut
        case "paste": self = .paste
        case "clear", "clearall": self = .clear
        case "undo": self = .undo
        case "redo": self = .redo
        case "erase", "erasearea", "selection": self = .erase
        case "select": self = .select
        default: return nil
        }
    }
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

/// 公共平滑工具：墨迹与 line/path/polyline 共用中点二次贝塞尔（C1 连续），支持按进度生长。
public enum StrokeSmoothing {
    /// 按折线长度裁剪到 progress（0...1），保留首点与插值终点。
    public static func trimmed(_ points: [CGPoint], progress: Double) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let t = max(0, min(1, progress.isFinite ? progress : 1))
        if t >= 0.999 { return points }
        guard points.count >= 2 else { return t > 0 ? points : [] }
        guard t > 0.0001 else { return [points[0]] }
        var lengths: [CGFloat] = []
        var total: CGFloat = 0
        for i in 1..<points.count {
            let d = hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            lengths.append(d)
            total += d
        }
        guard total > 0.0001 else { return [points[0]] }
        let target = total * CGFloat(t)
        var result: [CGPoint] = [points[0]]
        var acc: CGFloat = 0
        for i in 1..<points.count {
            let seg = lengths[i - 1]
            if acc + seg <= target {
                result.append(points[i])
                acc += seg
                if acc >= target - 0.0001 { break }
            } else {
                let remain = max(0, target - acc)
                let ratio = seg > 0 ? remain / seg : 0
                let p = CGPoint(x: points[i - 1].x + (points[i].x - points[i - 1].x) * ratio,
                                y: points[i - 1].y + (points[i].y - points[i - 1].y) * ratio)
                result.append(p)
                break
            }
        }
        return result
    }

    /// 生成平滑 CGPath（中点二次贝塞尔；1 点返回 nil 由调用方画圆点）。
    public static func path(for points: [CGPoint], progress: Double = 1) -> CGPath? {
        let pts = trimmed(points, progress: progress)
        guard pts.count >= 2 else { return nil }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        let path = CGMutablePath()
        path.move(to: pts[0])
        if pts.count == 2 {
            path.addLine(to: pts[1])
            return path
        }
        path.addLine(to: mid(pts[0], pts[1]))
        for i in 1..<(pts.count - 1) {
            path.addQuadCurve(to: mid(pts[i], pts[i + 1]), control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }
}

/// 模型墨迹点压力/时间推导：无显式压力时按相邻采样间距估计速度（越慢越粗），
/// 输出确定性且平滑的 pressure/time，不再全部硬编码 0.5。
public enum InkPressureSynthesizer {
    public static func synthesize(points: [CGPoint], baseWidth: Double = 4, baseSpeed: Double? = nil) -> [InkPoint] {
        guard !points.isEmpty else { return [] }
        if points.count == 1 {
            return [InkPoint(x: Double(points[0].x), y: Double(points[0].y), pressure: 0.62, time: 0)]
        }
        let safeWidth = max(0.5, min(64, baseWidth.isFinite ? baseWidth : 4))
        let referenceStep = max(6.0, safeWidth * 4.5)
        let speed = (baseSpeed ?? 720).isFinite ? max(60, baseSpeed ?? 720) : 720
        var rawPressures: [Double] = []
        var times: [Double] = [0]
        var cumulative = 0.0
        rawPressures.append(0.62)
        for i in 1..<points.count {
            let prev = points[i - 1], cur = points[i]
            let step = Double(hypot(cur.x - prev.x, cur.y - prev.y))
            cumulative += step
            // 采样间距大通常代表移动快 → 压力轻；间距小 → 压力重。首尾略收锋。
            let normalized = min(1.2, step / referenceStep)
            var pressure = 0.84 - normalized * 0.46
            if i == points.count - 1 { pressure *= 0.92 }
            rawPressures.append(max(0.22, min(0.92, pressure)))
            times.append(cumulative / speed)
        }
        // 3 点滑动平均，避免单点抖动。
        var pressures = rawPressures
        if rawPressures.count >= 3 {
            for i in 1..<(rawPressures.count - 1) {
                pressures[i] = rawPressures[i - 1] * 0.25 + rawPressures[i] * 0.5 + rawPressures[i + 1] * 0.25
            }
        }
        return (0..<points.count).map { i in
            InkPoint(x: Double(points[i].x), y: Double(points[i].y), pressure: pressures[i], time: times[i])
        }
    }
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

    /// 按点附近命中删除（橡皮手势/编辑）。
    @discardableResult
    public mutating func erase(near point: CGPoint, radius: Double) -> Int {
        let r2 = radius * radius
        let before = strokes.count
        strokes.removeAll { stroke in
            stroke.points.contains { p in
                let dx = p.x - point.x, dy = p.y - point.y
                return dx * dx + dy * dy <= r2
            }
        }
        return before - strokes.count
    }

    /// 按点附近选中笔触（copy/cut 目标）；返回命中的笔触 ID。
    public func strokeIDs(near point: CGPoint, radius: Double) -> [UUID] {
        let r2 = radius * radius
        return strokes.compactMap { stroke in
            let hit = stroke.points.contains { p in
                let dx = p.x - point.x, dy = p.y - point.y
                return dx * dx + dy * dy <= r2
            }
            return hit ? stroke.id : nil
        }
    }

    /// 取出并删除指定笔触（cut）；返回被剪切的副本供剪贴板保存。
    public mutating func cut(ids: Set<UUID>) -> [InkStroke] {
        let removed = strokes.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return [] }
        strokes.removeAll { ids.contains($0.id) }
        return removed
    }

    /// 粘贴笔触（重新分配 id，避免与现有冲突）。
    @discardableResult
    public mutating func paste(_ pasted: [InkStroke], offset: CGPoint = .zero) -> [InkStroke] {
        let newStrokes = pasted.map { stroke -> InkStroke in
            var copy = stroke
            copy.id = UUID()
            copy.points = copy.points.map { p in
                InkPoint(x: p.x + Double(offset.x), y: p.y + Double(offset.y), pressure: p.pressure, time: p.time)
            }
            return copy
        }
        strokes.append(contentsOf: newStrokes)
        return newStrokes
    }

    /// 平移指定笔触（selection 后 move）。
    @discardableResult
    public mutating func move(ids: Set<UUID>, dx: Double, dy: Double) -> Int {
        guard dx.isFinite, dy.isFinite else { return 0 }
        var moved = 0
        for index in strokes.indices where ids.contains(strokes[index].id) {
            strokes[index].points = strokes[index].points.map { p in
                InkPoint(x: p.x + dx, y: p.y + dy, pressure: p.pressure, time: p.time)
            }
            moved += 1
        }
        return moved
    }

    /// 修改指定笔触颜色。
    @discardableResult
    public mutating func setColor(ids: Set<UUID>, color: String) -> Int {
        var changed = 0
        for index in strokes.indices where ids.contains(strokes[index].id) {
            strokes[index].color = color
            changed += 1
        }
        return changed
    }

    /// 按矩形区域选中/删除（公开 selection 工具语义的本地等价）。
    public func strokeIDs(in rect: CGRect) -> [UUID] {
        strokes.compactMap { stroke in
            let hit = stroke.points.contains { rect.contains(CGPoint(x: $0.x, y: $0.y)) }
            return hit ? stroke.id : nil
        }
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
            let isHighlighter = stroke.tool == .highlighter
            let isEraser = stroke.tool == .eraser
            let alpha: CGFloat = isEraser ? 0.34 : (isHighlighter ? 0.24 : 0.95)
            let color = Self.color(stroke.color, alpha: alpha)
            let baseWidth = CGFloat(stroke.width) * (isHighlighter ? 2.4 : (isEraser ? 1.25 : 1.0))
            func pressureWidth(_ pressure: Double, taper: CGFloat = 1) -> CGFloat {
                let p = CGFloat(max(0, min(1, pressure)))
                return max(0.75, baseWidth * (0.38 + p * 1.02) * taper)
            }
            let pts = stroke.points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }

            if isEraser {
                // 橡皮轨迹视觉：柔和半透明白色擦除带（实际数据结构仍由 InkDocument.add 擦除笔触）。
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(alpha).cgColor)
                ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.setLineWidth(baseWidth)
                if pts.count == 1 {
                    let r = baseWidth / 2
                    ctx.fillEllipse(in: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2))
                } else if let path = StrokeSmoothing.path(for: pts) {
                    ctx.addPath(path)
                    ctx.strokePath()
                }
                ctx.restoreGState()
                continue
            }

            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setFillColor(color.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if isHighlighter {
                // 荧光笔：更宽、低透明度、柔和叠加（不使用私有混合/材质）。
                ctx.setBlendMode(.normal)
            }
            if pts.count == 1 {
                let r = baseWidth / 2
                ctx.fillEllipse(in: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2))
            } else if pts.count == 2 {
                let pressure = (stroke.points[0].pressure + stroke.points[1].pressure) / 2
                let width = pressureWidth(pressure)
                // 钢笔双层轻量笔锋：宽而淡的晕边 + 实色核心（纯代码，不搬素材）。
                if !isHighlighter && !isEraser {
                    ctx.setLineWidth(width * 1.32)
                    ctx.setStrokeColor(color.withAlphaComponent(color.alphaComponent * 0.22).cgColor)
                    ctx.move(to: pts[0])
                    ctx.addLine(to: pts[1])
                    ctx.strokePath()
                    ctx.setStrokeColor(color.cgColor)
                }
                ctx.setLineWidth(width)
                ctx.move(to: pts[0])
                ctx.addLine(to: pts[1])
                ctx.strokePath()
            } else {
                // 中点二次贝塞尔平滑：每段以上一/下一点的中点为端点、当前点为控制点，
                // 形成连续 C1 曲线，避免逐段折线的折角；宽度按各点压力插值（公开 CoreGraphics 路径）。
                func midpoint(_ a: InkPoint, _ b: InkPoint) -> CGPoint {
                    CGPoint(x: CGFloat((a.x + b.x) / 2) - origin.x, y: CGFloat((a.y + b.y) / 2) - origin.y)
                }
                let firstWidth = pressureWidth(stroke.points[0].pressure, taper: isHighlighter ? 1 : 0.82)
                let lastIndex = pts.count - 1
                let lastWidth = pressureWidth(stroke.points[lastIndex].pressure, taper: isHighlighter ? 1 : 0.78)
                // 先画整条柔和晕边（仅钢笔，轻微笔锋/墨韵；低透明度不影响主色）。
                if !isHighlighter {
                    ctx.setLineWidth(baseWidth * 1.22)
                    ctx.setStrokeColor(color.withAlphaComponent(color.alphaComponent * 0.18).cgColor)
                    ctx.move(to: pts[0])
                    ctx.addLine(to: midpoint(stroke.points[0], stroke.points[1]))
                    for i in 1..<(pts.count - 1) {
                        ctx.move(to: midpoint(stroke.points[i - 1], stroke.points[i]))
                        ctx.addQuadCurve(to: midpoint(stroke.points[i], stroke.points[i + 1]), control: pts[i])
                        ctx.strokePath()
                    }
                    ctx.move(to: midpoint(stroke.points[lastIndex - 1], stroke.points[lastIndex]))
                    ctx.addLine(to: pts[lastIndex])
                    ctx.strokePath()
                    ctx.setStrokeColor(color.cgColor)
                }
                ctx.setLineWidth(firstWidth)
                ctx.move(to: pts[0])
                ctx.addLine(to: midpoint(stroke.points[0], stroke.points[1]))
                ctx.strokePath()
                for i in 1..<(pts.count - 1) {
                    let pressure = stroke.points[i].pressure
                    let taper: CGFloat = isHighlighter ? 1 : (i == 1 || i == pts.count - 2 ? 0.94 : 1)
                    ctx.setLineWidth(pressureWidth(pressure, taper: taper))
                    ctx.move(to: midpoint(stroke.points[i - 1], stroke.points[i]))
                    ctx.addQuadCurve(to: midpoint(stroke.points[i], stroke.points[i + 1]), control: pts[i])
                    ctx.strokePath()
                }
                ctx.setLineWidth(lastWidth)
                ctx.move(to: midpoint(stroke.points[lastIndex - 1], stroke.points[lastIndex]))
                ctx.addLine(to: pts[lastIndex])
                ctx.strokePath()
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
