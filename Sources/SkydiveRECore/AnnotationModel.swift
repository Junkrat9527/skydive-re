import Foundation
import AppKit
import CoreGraphics

/// 批注类型：覆盖基础形状、文字/序号、高亮、手绘路径/折线、聚光/暗化遮罩。
public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case arrow
    case line
    case rect
    case ellipse
    case text
    case badge
    case highlight
    case spotlight
    case dim
    case path
    /// 官方 platter 的本地 clean-room 实现：圆角玻璃/磨砂底板（自绘渐变/高光/描边，不使用官方素材或 shader）。
    case platter
    /// 精确圆弧（CoreGraphics 真圆弧，不使用折线采样近似）。
    case arc
    /// 角度批注：两条射线 + 角度弧；points = [顶点, 射线1端点, 射线2端点]。
    case angle
}

/// 一条桌面批注：带 id、颜色、线宽、透明度、全局屏幕点坐标、所属显示器与层级顺序。
/// 坐标统一使用 DisplayInfo 的 CoreGraphics 全局屏幕点（左上原点，可含负坐标）。
public struct Annotation: Codable, Equatable, Identifiable, Sendable {
    public static let defaultLineWidth: Double = 4
    public static let defaultOpacity: Double = 1
    public static let defaultFontSize: Int = 22
    public static let defaultBadgeSize: Int = 30

    public var id: UUID
    public var kind: AnnotationKind
    /// 箭头/折线/手绘路径/序号圆心的全局点；矩形/椭圆/高亮/聚光/暗化坐标在 rect。
    public var points: [CGPoint]
    public var rect: CGRect?
    public var text: String?
    public var color: String?
    public var lineWidth: Double
    public var opacity: Double
    public var fontSize: Int
    public var backgroundColor: String?
    /// left / center / right（文字锚点对齐方式）。
    public var alignment: String
    /// 所属显示器（CGDirectDisplayID）；多屏渲染只画到对应显示器，不串屏。
    public var displayID: CGDirectDisplayID?
    public var badgeNumber: Int?
    /// 分层顺序：数值小先画、数值大后画（同值时保持数组插入顺序）。
    public var zIndex: Int
    public var createdAt: Double
    /// arc 半径（points[0] 为圆心）。
    public var radius: Double?
    /// arc/angle 起始角度（度；0° 向右，屏幕坐标中正方向为顺时针）。
    public var startDegrees: Double?
    /// arc/angle 结束角度（度）。
    public var endDegrees: Double?
    /// 文字行距（点）；nil 使用按字号推导的默认行距。
    public var lineSpacing: Double?
    /// 文字按框宽换行（点）；nil 时若有 rect 则使用 rect.width，否则仅在显式换行处换行。
    public var maxWidth: Double?
    /// 文字粗细：regular / medium / semibold / bold / heavy；nil 默认 semibold。
    public var fontWeight: String?
    /// 文字阴影开关；nil 默认自动（浅色背景/浅色文字时加轻微阴影）。
    public var textShadow: Bool?
    /// 文字描边宽度（点，0 表示不描边）。
    public var textStrokeWidth: Double?
    /// 文字描边颜色（缺省根据文字颜色/背景推导）。
    public var textStrokeColor: String?
    /// 材质提示：platter/text 背景可使用 "glass" / "frosted" / "solid"（本地 clean-room 近似，不是官方 shader）。
    public var material: String?

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        points: [CGPoint] = [],
        rect: CGRect? = nil,
        text: String? = nil,
        color: String? = nil,
        lineWidth: Double = Annotation.defaultLineWidth,
        opacity: Double = Annotation.defaultOpacity,
        fontSize: Int = Annotation.defaultFontSize,
        backgroundColor: String? = nil,
        alignment: String = "left",
        displayID: CGDirectDisplayID? = nil,
        badgeNumber: Int? = nil,
        zIndex: Int = 0,
        createdAt: Double = 0,
        radius: Double? = nil,
        startDegrees: Double? = nil,
        endDegrees: Double? = nil,
        lineSpacing: Double? = nil,
        maxWidth: Double? = nil,
        fontWeight: String? = nil,
        textShadow: Bool? = nil,
        textStrokeWidth: Double? = nil,
        textStrokeColor: String? = nil,
        material: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.points = points
        self.rect = rect
        self.text = text
        self.color = color
        let width = lineWidth.isFinite ? lineWidth : Annotation.defaultLineWidth
        self.lineWidth = max(0.5, min(64, width))
        let alpha = opacity.isFinite ? opacity : Annotation.defaultOpacity
        self.opacity = max(0, min(1, alpha))
        self.fontSize = max(8, min(160, fontSize))
        self.backgroundColor = backgroundColor
        let normalizedAlignment = alignment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.alignment = ["left", "center", "right"].contains(normalizedAlignment) ? normalizedAlignment : "left"
        self.displayID = displayID
        self.badgeNumber = badgeNumber
        self.zIndex = zIndex
        self.createdAt = max(0, createdAt)
        self.radius = radius.flatMap { $0.isFinite ? max(0.5, min(100_000, $0)) : nil }
        self.startDegrees = startDegrees.flatMap { $0.isFinite ? $0 : nil }
        self.endDegrees = endDegrees.flatMap { $0.isFinite ? $0 : nil }
        self.lineSpacing = lineSpacing.flatMap { $0.isFinite ? max(0, min(120, $0)) : nil }
        self.maxWidth = maxWidth.flatMap { $0.isFinite ? max(1, min(20_000, $0)) : nil }
        let trimmedWeight = fontWeight?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.fontWeight = ["regular", "medium", "semibold", "bold", "heavy"].contains(trimmedWeight ?? "") ? trimmedWeight : nil
        self.textShadow = textShadow
        self.textStrokeWidth = textStrokeWidth.flatMap { $0.isFinite ? max(0, min(16, $0)) : nil }
        self.textStrokeColor = textStrokeColor
        let trimmedMaterial = material?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.material = ["glass", "frosted", "solid", "dark", "light"].contains(trimmedMaterial ?? "") ? trimmedMaterial : nil
    }

    /// 用于判定所属显示器的锚点（矩形取中心，其余取首个点）。
    public var anchorPoint: CGPoint {
        if let rect { return CGPoint(x: rect.midX, y: rect.midY) }
        return points.first ?? .zero
    }

    /// 返回标准化副本（钳制线宽/透明度/字号/对齐与坐标合法性）。
    public func normalized(lineWidth: Double? = nil, opacity: Double? = nil, fontSize: Int? = nil) -> Annotation {
        var copy = self
        let w = lineWidth ?? self.lineWidth
        copy.lineWidth = max(0.5, min(64, w.isFinite ? w : Annotation.defaultLineWidth))
        let a = opacity ?? self.opacity
        copy.opacity = max(0, min(1, a.isFinite ? a : Annotation.defaultOpacity))
        let size = fontSize ?? self.fontSize
        copy.fontSize = max(8, min(160, size))
        let normalizedAlignment = copy.alignment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        copy.alignment = ["left", "center", "right"].contains(normalizedAlignment) ? normalizedAlignment : "left"
        copy.points = copy.points.filter { $0.x.isFinite && $0.y.isFinite }
        if let radius = copy.radius {
            copy.radius = radius.isFinite ? max(0.5, min(100_000, radius)) : nil
        }
        if let start = copy.startDegrees, !start.isFinite { copy.startDegrees = nil }
        if let end = copy.endDegrees, !end.isFinite { copy.endDegrees = nil }
        if let spacing = copy.lineSpacing { copy.lineSpacing = spacing.isFinite ? max(0, min(120, spacing)) : nil }
        if let width = copy.maxWidth { copy.maxWidth = width.isFinite ? max(1, min(20_000, width)) : nil }
        if let stroke = copy.textStrokeWidth { copy.textStrokeWidth = stroke.isFinite ? max(0, min(16, stroke)) : nil }
        if let weight = copy.fontWeight {
            let normalized = weight.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            copy.fontWeight = ["regular", "medium", "semibold", "bold", "heavy"].contains(normalized) ? normalized : nil
        }
        if let material = copy.material {
            let normalized = material.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            copy.material = ["glass", "frosted", "solid", "dark", "light"].contains(normalized) ? normalized : nil
        }
        if let r = copy.rect {
            copy.rect = CGRect(
                x: r.minX.isFinite ? r.minX : 0,
                y: r.minY.isFinite ? r.minY : 0,
                width: max(0, r.width.isFinite ? r.width : 0),
                height: max(0, r.height.isFinite ? r.height : 0)
            )
        }
        return copy
    }
}

/// 兼容旧名称（原 AnnotationShape 枚举 → 富批注结构）。
public typealias AnnotationShape = Annotation

/// 颜色/透明度/线宽解析：支持命名颜色、#rgb/#rrggbb/#rrggbbaa、rgb()/rgba()。
public enum AnnotationColor {
    public static func nsColor(_ raw: String?, opacity: Double = 1, defaultColor: String = "blue") -> NSColor {
        let outerAlpha = CGFloat(opacity.isFinite ? max(0, min(1, opacity)) : 1)
        let parsed = parse(raw, fallback: defaultColor)
        let rawAlpha = parsed.usingColorSpace(.sRGB)?.alphaComponent ?? parsed.alphaComponent
        let combined = max(0, min(1, outerAlpha * rawAlpha))
        return parsed.withAlphaComponent(combined)
    }

    public static func cgColor(_ raw: String?, opacity: Double = 1, defaultColor: String = "blue") -> CGColor {
        nsColor(raw, opacity: opacity, defaultColor: defaultColor).cgColor
    }

    private static func parse(_ raw: String?, fallback: String) -> NSColor {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return named(fallback) ?? .systemBlue }
        if let hex = parseHex(trimmed) { return hex }
        if let functional = parseFunctional(trimmed) { return functional }
        let namedColor = named(trimmed)
        if let namedColor { return namedColor }
        return named(fallback) ?? .systemBlue
    }

    private static func named(_ raw: String) -> NSColor? {
        switch raw.lowercased() {
        case "red": return .systemRed
        case "green": return .systemGreen
        case "blue": return .systemBlue
        case "yellow": return .systemYellow
        case "orange": return .systemOrange
        case "cyan", "aqua": return .systemCyan
        case "magenta", "purple", "pink": return .systemPurple
        case "white": return .white
        case "black": return .black
        case "gray", "grey": return .systemGray
        default: return nil
        }
    }

    private static func parseHex(_ raw: String) -> NSColor? {
        var hex = raw
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard !hex.isEmpty, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        let value: UInt64
        switch hex.count {
        case 3:
            var expanded = ""
            for ch in hex { expanded.append(ch); expanded.append(ch) }
            guard let parsed = UInt64(expanded, radix: 16) else { return nil }
            value = (parsed << 8) | 0xFF
        case 6:
            guard let parsed = UInt64(hex, radix: 16) else { return nil }
            value = (parsed << 8) | 0xFF
        case 8:
            guard let parsed = UInt64(hex, radix: 16) else { return nil }
            value = parsed
        default:
            return nil
        }
        let r = CGFloat((value >> 24) & 0xFF) / 255
        let g = CGFloat((value >> 16) & 0xFF) / 255
        let b = CGFloat((value >> 8) & 0xFF) / 255
        let a = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func parseFunctional(_ raw: String) -> NSColor? {
        let lower = raw.lowercased()
        guard lower.hasPrefix("rgb(") || lower.hasPrefix("rgba("), lower.hasSuffix(")") else { return nil }
        let open = lower.firstIndex(of: "(")!
        let close = lower.lastIndex(of: ")")!
        var parts = lower[lower.index(after: open)..<close]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        if parts.count == 3 { parts.append("1") }
        guard let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]), let a = Double(parts[3]) else { return nil }
        func channel(_ v: Double) -> CGFloat { CGFloat(max(0, min(255, v)) / 255) }
        let alpha = a > 1 ? min(1, a / 255) : max(0, a)
        return NSColor(srgbRed: channel(r), green: channel(g), blue: channel(b), alpha: CGFloat(alpha))
    }

    /// 供离线断言：返回 sRGB 分量（r,g,b,a 0...1）；无法转换返回 nil。
    public static func srgbComponents(_ color: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        guard let converted = color.usingColorSpace(.sRGB) else { return nil }
        return (converted.redComponent, converted.greenComponent, converted.blueComponent, converted.alphaComponent)
    }
}

/// 全局坐标 → 显示器归属：用于给新批注绑定 displayID，避免跨屏串画。
public enum AnnotationDisplayResolver {
    public static func anchorPoint(for annotation: Annotation) -> CGPoint {
        annotation.anchorPoint
    }

    /// 根据批注锚点找到所属显示器；多屏重叠取第一个；显式 rect/point 都落在屏外时返回 nil。
    public static func displayID(for annotation: Annotation, displays: [DisplayInfo]) -> CGDirectDisplayID? {
        if let explicit = annotation.displayID { return explicit }
        let anchor = annotation.anchorPoint
        if let hit = DisplaySelector.displayID(containing: anchor, in: displays) {
            return hit
        }
        if let rect = annotation.rect {
            let corners = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.minX, y: rect.maxY),
                CGPoint(x: rect.maxX, y: rect.maxY)
            ]
            for corner in corners {
                if let hit = DisplaySelector.displayID(containing: corner, in: displays) { return hit }
            }
        }
        return nil
    }
}

/// 纯逻辑批注文档 + 撤销/重做/层级顺序；控制器与离线自测共用。
public struct AnnotationDocument: Equatable, Sendable {
    public var annotations: [Annotation]
    public var ink: InkDocument

    public init(annotations: [Annotation] = [], ink: InkDocument = InkDocument()) {
        self.annotations = annotations
        self.ink = ink
    }

    public var isEmpty: Bool { annotations.isEmpty && ink.isEmpty }

    /// 按层级顺序返回（zIndex 升序；同 zIndex 保持插入顺序）。
    public var orderedAnnotations: [Annotation] {
        annotations.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.zIndex == rhs.element.zIndex { return lhs.offset < rhs.offset }
                return lhs.element.zIndex < rhs.element.zIndex
            }
            .map(\.element)
    }

    public var nextZIndex: Int {
        (annotations.map(\.zIndex).max() ?? -1) + 1
    }

    public var nextBadgeNumber: Int {
        (annotations.compactMap(\.badgeNumber).max() ?? 0) + 1
    }

    public mutating func append(_ annotation: Annotation) -> Annotation {
        var normalized = annotation.normalized()
        if normalized.zIndex == 0 && !annotations.isEmpty {
            normalized.zIndex = nextZIndex
        } else if normalized.zIndex == 0 {
            normalized.zIndex = 0
        }
        if normalized.kind == .badge {
            if normalized.badgeNumber == nil {
                normalized.badgeNumber = nextBadgeNumber
            }
            if normalized.text == nil || normalized.text?.isEmpty == true {
                normalized.text = normalized.badgeNumber.map(String.init)
            }
        }
        annotations.append(normalized)
        return normalized
    }

    @discardableResult
    public mutating func removeAnnotation(id: UUID) -> Bool {
        let before = annotations.count
        annotations.removeAll { $0.id == id }
        return annotations.count != before
    }

    /// 支持 UUID 字符串或 1-based 顺序序号（按插入数组顺序）。
    @discardableResult
    public mutating func removeAnnotation(idString: String) -> Bool {
        let trimmed = idString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let id = UUID(uuidString: trimmed) {
            return removeAnnotation(id: id)
        }
        if let index = Int(trimmed), index >= 1, index <= annotations.count {
            annotations.remove(at: index - 1)
            return true
        }
        // 允许按 badge 序号删除
        if let number = Int(trimmed), let idx = annotations.firstIndex(where: { $0.badgeNumber == number }) {
            annotations.remove(at: idx)
            return true
        }
        return false
    }

    @discardableResult
    public mutating func bringToFront(id: UUID) -> Bool {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return false }
        let maxZ = annotations.map(\.zIndex).max() ?? 0
        annotations[idx].zIndex = maxZ + 1
        return true
    }

    @discardableResult
    public mutating func sendToBack(id: UUID) -> Bool {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return false }
        let minZ = annotations.map(\.zIndex).min() ?? 0
        annotations[idx].zIndex = minZ - 1
        return true
    }

    public mutating func clearAnnotations() {
        annotations.removeAll()
    }

    public mutating func clearAll() {
        annotations.removeAll()
        ink.clear()
    }
}

/// 带撤销/重做的批注历史（快照式，最多保留 50 步）。
public struct AnnotationHistory: Equatable, Sendable {
    public static let maxHistory = 50
    public private(set) var document: AnnotationDocument
    private var undoStack: [AnnotationDocument] = []
    private var redoStack: [AnnotationDocument] = []

    public init(document: AnnotationDocument = AnnotationDocument()) {
        self.document = document
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoDepth: Int { undoStack.count }
    public var redoDepth: Int { redoStack.count }

    /// 所有修改都通过此入口，自动记录撤销快照并清空重做栈。
    @discardableResult
    public mutating func perform(_ mutate: (inout AnnotationDocument) -> Void) -> Bool {
        let before = document
        var next = document
        mutate(&next)
        guard next != before else { return false }
        undoStack.append(before)
        if undoStack.count > AnnotationHistory.maxHistory {
            undoStack.removeFirst(undoStack.count - AnnotationHistory.maxHistory)
        }
        redoStack.removeAll()
        document = next
        return true
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(document)
        document = previous
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(document)
        document = next
        return true
    }

    @discardableResult
    public mutating func removeAnnotation(idString: String) -> Bool {
        perform { doc in _ = doc.removeAnnotation(idString: idString) }
    }

    @discardableResult
    public mutating func removeAnnotation(id: UUID) -> Bool {
        perform { doc in _ = doc.removeAnnotation(id: id) }
    }

    @discardableResult
    public mutating func clearAll() -> Bool {
        perform { doc in doc.clearAll() }
    }

    public mutating func resetHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

/// 离屏/视图共用的批注渲染器。坐标：origin 为当前显示器/画布左上角全局点；ctx 使用 y 向下坐标系（与 flipped NSView 一致）。
public enum AnnotationRenderer {
    public static func render(
        annotations: [Annotation],
        in ctx: CGContext,
        origin: CGPoint,
        canvasSize: CGSize,
        displayID: CGDirectDisplayID? = nil,
        globalOpacity: Double = 1,
        appearProgressByID: [UUID: Double] = [:]
    ) {
        let canvasRect = CGRect(origin: .zero, size: canvasSize)
        let globalCanvas = CGRect(origin: origin, size: canvasSize)
        let ordered = annotations.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.zIndex == rhs.element.zIndex { return lhs.offset < rhs.offset }
                return lhs.element.zIndex < rhs.element.zIndex
            }
            .map(\.element)

        for annotation in ordered {
            if !belongsToDisplay(annotation, displayID: displayID, globalCanvas: globalCanvas) { continue }
            let appearRaw = appearProgressByID[annotation.id] ?? 1
            let appear = CGFloat(max(0, min(1, appearRaw.isFinite ? appearRaw : 1)))
            let ease = appear * appear * (3 - 2 * appear)
            let effectiveOpacity = max(0, min(1, annotation.opacity)) * max(0, min(1, globalOpacity)) * Double(ease)
            guard effectiveOpacity > 0.001 else { continue }
            ctx.saveGState()
            ctx.clip(to: canvasRect)
            if appear < 0.999 && annotation.kind != .dim && annotation.kind != .spotlight {
                // 克制的出现动画：淡入 + 轻微缩放（围绕批注锚点，不影响布局/状态机）。
                let anchorGlobal = annotation.anchorPoint
                let anchor = local(anchorGlobal, origin: origin)
                let scale = CGFloat(0.96 + 0.04 * ease)
                ctx.translateBy(x: anchor.x, y: anchor.y)
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -anchor.x, y: -anchor.y)
            }
            draw(annotation, in: ctx, origin: origin, canvasRect: canvasRect, opacity: effectiveOpacity, appear: ease)
            ctx.restoreGState()
        }
    }

    private static func belongsToDisplay(_ annotation: Annotation, displayID: CGDirectDisplayID?, globalCanvas: CGRect) -> Bool {
        if let own = annotation.displayID {
            guard let target = displayID else { return true }
            return own == target
        }
        guard let target = displayID else { return true }
        _ = target
        // 未显式绑定显示器时，仅当锚点落在当前画布全局范围内才画，避免跨屏串画。
        if annotation.kind == .dim && annotation.rect == nil { return false }
        return globalCanvas.contains(annotation.anchorPoint)
    }

    private static func draw(_ annotation: Annotation, in ctx: CGContext, origin: CGPoint, canvasRect: CGRect, opacity: Double, appear: CGFloat) {
        switch annotation.kind {
        case .arrow:
            guard annotation.points.count >= 2 else { return }
            let p1 = local(annotation.points[0], origin: origin)
            let p2 = local(annotation.points[1], origin: origin)
            let stroke = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue")
            ctx.setStrokeColor(stroke)
            ctx.setFillColor(stroke)
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            // 箭头线可随出现进度生长；箭头头部保持完整比例。
            let grown = CGPoint(x: p1.x + (p2.x - p1.x) * appear, y: p1.y + (p2.y - p1.y) * appear)
            ctx.move(to: p1)
            ctx.addLine(to: grown)
            ctx.strokePath()
            let angle = atan2(grown.y - p1.y, grown.x - p1.x)
            let headLength = max(10, CGFloat(annotation.lineWidth) * 3.5) * max(0.35, CGFloat(appear))
            let left = CGPoint(x: grown.x - headLength * cos(angle - .pi / 6), y: grown.y - headLength * sin(angle - .pi / 6))
            let right = CGPoint(x: grown.x - headLength * cos(angle + .pi / 6), y: grown.y - headLength * sin(angle + .pi / 6))
            ctx.move(to: grown)
            ctx.addLine(to: left)
            ctx.addLine(to: right)
            ctx.closePath()
            ctx.fillPath()

        case .line, .path:
            guard !annotation.points.isEmpty else { return }
            let pts = annotation.points.map { local($0, origin: origin) }
            let stroke = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue")
            ctx.setStrokeColor(stroke)
            ctx.setFillColor(stroke)
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if pts.count == 1 {
                let r = CGFloat(annotation.lineWidth) / 2
                let dot = CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2)
                ctx.fillEllipse(in: dot)
            } else if let path = StrokeSmoothing.path(for: pts, progress: appear) {
                // 与墨迹共用中点二次贝塞尔平滑工具（line/path/polyline 不再逐段折线）。
                ctx.addPath(path)
                ctx.strokePath()
            }

        case .rect:
            guard let rect = annotation.rect else { return }
            let r = local(rect, origin: origin)
            ctx.setStrokeColor(AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue"))
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.setLineJoin(.round)
            if appear < 0.999 {
                let trim = rectTrimmedPath(r, progress: appear, corner: max(2, CGFloat(annotation.lineWidth) * 0.8))
                ctx.addPath(trim)
                ctx.strokePath()
            } else {
                ctx.stroke(r)
            }

        case .ellipse:
            guard let rect = annotation.rect else { return }
            let r = local(rect, origin: origin)
            ctx.setStrokeColor(AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue"))
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            if appear < 0.999 {
                // 椭圆描边按角度生长（轻微描边动画）。
                let center = CGPoint(x: r.midX, y: r.midY)
                let rx = r.width / 2, ry = r.height / 2
                let end = CGFloat.pi * 2 * appear - .pi / 2
                let steps = max(8, Int(64 * appear))
                for i in 0...steps {
                    let t = -.pi / 2 + (end + .pi / 2) * CGFloat(i) / CGFloat(max(1, steps))
                    let p = CGPoint(x: center.x + cos(t) * rx, y: center.y + sin(t) * ry)
                    if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
                }
                ctx.strokePath()
            } else {
                ctx.strokeEllipse(in: r)
            }

        case .highlight:
            guard let rect = annotation.rect else { return }
            let r = local(rect, origin: origin)
            let color = AnnotationColor.cgColor(annotation.color, opacity: opacity * 0.35, defaultColor: "yellow")
            ctx.setFillColor(color)
            let corner = max(0, min(6, min(r.width, r.height) * 0.15))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil))
            ctx.fillPath()

        case .spotlight:
            guard let rect = annotation.rect else { return }
            let hole = local(rect, origin: origin)
            let mask = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "black")
            ctx.setFillColor(mask)
            ctx.fill(canvasRect)
            ctx.setBlendMode(.clear)
            let corner = max(0, min(12, min(hole.width, hole.height) * 0.12))
            ctx.addPath(CGPath(roundedRect: hole, cornerWidth: corner, cornerHeight: corner, transform: nil))
            ctx.fillPath()
            ctx.setBlendMode(.normal)

        case .dim:
            let fillColor = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "black")
            ctx.setFillColor(fillColor)
            if let rect = annotation.rect {
                ctx.fill(local(rect, origin: origin))
            } else {
                ctx.fill(canvasRect)
            }

        case .text:
            drawText(annotation, in: ctx, origin: origin, opacity: opacity)

        case .badge:
            guard let center = annotation.points.first ?? annotation.rect.map({ CGPoint(x: $0.midX, y: $0.midY) }) else { return }
            let c = local(center, origin: origin)
            let diameter = CGFloat(max(12, annotation.fontSize))
            let radius = diameter / 2
            let circle = CGRect(x: c.x - radius, y: c.y - radius, width: diameter, height: diameter)
            let fill = AnnotationColor.nsColor(annotation.color, opacity: opacity, defaultColor: "red")
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: NSColor.black.withAlphaComponent(0.3 * CGFloat(opacity)).cgColor)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(CGFloat(opacity)).cgColor)
            ctx.setLineWidth(max(1, CGFloat(annotation.lineWidth) * 0.5))
            ctx.strokeEllipse(in: circle)
            let label = annotation.text ?? annotation.badgeNumber.map(String.init) ?? ""
            if !label.isEmpty {
                let fontSize = max(9, CGFloat(annotation.fontSize) * 0.52)
                drawCenteredText(label, center: c, fontSize: fontSize, color: NSColor.white.withAlphaComponent(CGFloat(opacity)), in: ctx)
            }

        case .platter:
            drawPlatter(annotation, in: ctx, origin: origin, opacity: opacity)

        case .arc:
            guard let centerPoint = annotation.points.first, let radius = annotation.radius, radius > 0 else { return }
            let center = local(centerPoint, origin: origin)
            let start = annotation.startDegrees ?? 0
            let rawEnd = annotation.endDegrees ?? (start + 180)
            var end = rawEnd
            while end < start { end += 360 }
            if abs(end - start) < 0.001 { end = start + 360 }
            let animatedEnd = start + (end - start) * Double(appear)
            let stroke = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue")
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addArc(
                center: center,
                radius: CGFloat(radius),
                startAngle: CGFloat(start * .pi / 180),
                endAngle: CGFloat(animatedEnd * .pi / 180),
                clockwise: false
            )
            ctx.strokePath()

        case .angle:
            guard annotation.points.count >= 3 else { return }
            let vertex = local(annotation.points[0], origin: origin)
            let firstFull = local(annotation.points[1], origin: origin)
            let secondFull = local(annotation.points[2], origin: origin)
            let first = CGPoint(x: vertex.x + (firstFull.x - vertex.x) * appear, y: vertex.y + (firstFull.y - vertex.y) * appear)
            let second = CGPoint(x: vertex.x + (secondFull.x - vertex.x) * appear, y: vertex.y + (secondFull.y - vertex.y) * appear)
            let stroke = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "orange")
            ctx.setStrokeColor(stroke)
            ctx.setFillColor(stroke)
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            // 两条射线 + 端点箭头。
            let headLength = max(8, CGFloat(annotation.lineWidth) * 2.2) * max(0.35, appear)
            for endpoint in [first, second] {
                ctx.move(to: vertex)
                ctx.addLine(to: endpoint)
                ctx.strokePath()
                let rayAngle = atan2(endpoint.y - vertex.y, endpoint.x - vertex.x)
                ctx.move(to: endpoint)
                ctx.addLine(to: CGPoint(x: endpoint.x - headLength * cos(rayAngle - 0.45), y: endpoint.y - headLength * sin(rayAngle - 0.45)))
                ctx.move(to: endpoint)
                ctx.addLine(to: CGPoint(x: endpoint.x - headLength * cos(rayAngle + 0.45), y: endpoint.y - headLength * sin(rayAngle + 0.45)))
                ctx.strokePath()
            }
            // 角度弧：取两射线之间的小弧，半径按射线长度自适应。
            let a1 = atan2(first.y - vertex.y, first.x - vertex.x)
            let a2 = atan2(second.y - vertex.y, second.x - vertex.x)
            let len1 = hypot(first.x - vertex.x, first.y - vertex.y)
            let len2 = hypot(second.x - vertex.x, second.y - vertex.y)
            let arcRadius = max(18, min(64, min(len1, len2) * 0.35))
            var delta = a2 - a1
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            if abs(delta) > 0.01 {
                ctx.addArc(center: vertex, radius: arcRadius, startAngle: a1, endAngle: a1 + delta, clockwise: delta < 0)
                ctx.strokePath()
            }
        }
    }

    /// 圆角矩形描边随出现进度生长（从左上边开始顺时针，近似描边动画）。
    private static func rectTrimmedPath(_ rect: CGRect, progress: CGFloat, corner: CGFloat) -> CGPath {
        let perimeter = max(1, 2 * (rect.width + rect.height))
        let target = perimeter * max(0, min(1, progress))
        let path = CGMutablePath()
        let start = CGPoint(x: rect.minX, y: rect.minY)
        path.move(to: start)
        var remaining = target
        let corners: [(CGPoint, CGPoint)] = [
            (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)),
            (start, start)
        ]
        var current = start
        for cornerPoint in corners {
            guard remaining > 0 else { break }
            let dx = cornerPoint.0.x - current.x
            let dy = cornerPoint.0.y - current.y
            let len = hypot(dx, dy)
            if len <= 0.001 { continue }
            if remaining >= len {
                path.addLine(to: cornerPoint.0)
                remaining -= len
                current = cornerPoint.0
            } else {
                let t = remaining / len
                path.addLine(to: CGPoint(x: current.x + dx * t, y: current.y + dy * t))
                remaining = 0
            }
        }
        _ = corner
        return path
    }

    /// 圆角玻璃/磨砂底板：纯公开 CoreGraphics 自绘材质（continuous 风格圆角 + 渐变/顶部柔光/内阴影/微噪点/边缘高光/投影）。
    /// clean-room 近似，不使用官方素材/shader/配色文本；窗口级磨砂由 HUD/系统材质另行提供，离线 bitmap 始终由此 CG 渲染兜底。
    private static func drawPlatter(_ annotation: Annotation, in ctx: CGContext, origin: CGPoint, opacity: Double) {
        guard let rect = annotation.rect else { return }
        let r = local(rect, origin: origin)
        guard r.width > 0, r.height > 0 else { return }
        let maxCorner = min(r.width, r.height) / 2
        let defaultCorner = min(20, min(r.width, r.height) * 0.20)
        let corner = max(0, min(maxCorner, CGFloat(annotation.radius ?? defaultCorner)))
        let path = continuousRoundedPath(rect: r, cornerRadius: corner)
        let base = AnnotationColor.nsColor(annotation.color, opacity: opacity, defaultColor: "black")
            .usingColorSpace(.sRGB) ?? NSColor.black
        let alpha = max(0, min(1, CGFloat(opacity) * base.alphaComponent))
        let baseColor = NSColor(srgbRed: base.redComponent, green: base.greenComponent, blue: base.blueComponent, alpha: alpha)
        let material = (annotation.material ?? "").lowercased()
        let isLight = material == "light" || baseColor.brightnessComponent > 0.65
        let space = CGColorSpaceCreateDeviceRGB()

        // 1) 外部柔和投影（向下偏移）。
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 18, color: NSColor.black.withAlphaComponent(0.32 * alpha).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(baseColor.withAlphaComponent(max(0.10, alpha * 0.62)).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // 2) 内部材质（裁剪到 continuous 圆角路径）。
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let topColor = isLight
            ? NSColor(calibratedWhite: 1, alpha: min(0.78, alpha * 0.82))
            : NSColor(calibratedWhite: 1, alpha: min(0.30, alpha * 0.34))
        let midColor = baseColor.withAlphaComponent(max(0.20, alpha * 0.58))
        let bottomColor = NSColor(calibratedWhite: 0, alpha: min(0.62, max(0.18, alpha * 0.52)))
        if let gradient = CGGradient(colorsSpace: space, colors: [topColor.cgColor, midColor.cgColor, bottomColor.cgColor] as CFArray, locations: [0, 0.46, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: r.midX, y: r.minY),
                end: CGPoint(x: r.midX, y: r.maxY),
                options: []
            )
        }
        // 顶部偏左柔光（径向渐变，模拟玻璃受光）。
        let glowCenter = CGPoint(x: r.minX + r.width * 0.30, y: r.minY + r.height * 0.12)
        let glowRadius = max(r.width, r.height) * 0.62
        if let glow = CGGradient(colorsSpace: space, colors: [
            NSColor(calibratedWhite: 1, alpha: min(0.26, alpha * 0.30)).cgColor,
            NSColor(calibratedWhite: 1, alpha: 0).cgColor
        ] as CFArray, locations: [0, 1]) {
            ctx.drawRadialGradient(glow, startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: glowRadius, options: [])
        }

        // 玻璃斜向高光带（低透明度多边形）。
        let sheen = CGMutablePath()
        sheen.move(to: CGPoint(x: r.minX + r.width * 0.08, y: r.minY))
        sheen.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.minY))
        sheen.addLine(to: CGPoint(x: r.minX + r.width * 0.16, y: r.maxY))
        sheen.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        sheen.closeSubpath()
        ctx.addPath(sheen)
        ctx.setFillColor(NSColor(calibratedWhite: 1, alpha: 0.045 * alpha).cgColor)
        ctx.fillPath()

        // 内阴影：沿路径内描边 + 阴影偏移，裁剪后形成内侧压暗。
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: NSColor.black.withAlphaComponent(0.30 * alpha).cgColor)
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.18 * alpha).cgColor)
        ctx.setLineWidth(12)
        ctx.strokePath()
        ctx.restoreGState()

        // 细微代码生成噪点（确定性 LCG，不依赖任何图片素材），仅低透明度颗粒感。
        let grainCount = min(120, max(24, Int((r.width * r.height) / 1100)))
        var seed: UInt32 = 0x9E3779B9
        for index in 0..<grainCount {
            seed = seed &* 1664525 &+ 1013904223
            let fx = CGFloat(seed & 0xFFFF) / 65535.0
            seed = seed &* 1664525 &+ 1013904223
            let fy = CGFloat(seed & 0xFFFF) / 65535.0
            let px = r.minX + fx * r.width
            let py = r.minY + fy * r.height
            let vertical = (index % 2 == 0)
            let size = CGSize(width: vertical ? 1.0 : 1.8, height: vertical ? 1.8 : 1.0)
            ctx.setFillColor((vertical ? NSColor.white : NSColor.black).withAlphaComponent(0.022 * alpha).cgColor)
            ctx.fill(CGRect(x: px, y: py, width: size.width, height: size.height))
        }
        ctx.restoreGState()

        // 3) 边缘高光 + 深色外描边（增强玻璃边界）。
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.22 * alpha).cgColor)
        ctx.setLineWidth(2.2)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedWhite: 1, alpha: min(0.46, 0.55 * alpha)).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        // 顶部内高光线（只在顶部区域，避免整圈发白）。
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let topLine = CGRect(x: r.minX + corner * 0.6, y: r.minY + 1.5, width: max(0, r.width - corner * 1.2), height: max(0.8, min(2.0, r.height * 0.05)))
        ctx.setFillColor(NSColor(calibratedWhite: 1, alpha: min(0.28, alpha * 0.34)).cgColor)
        ctx.addPath(CGPath(roundedRect: topLine, cornerWidth: topLine.height / 2, cornerHeight: topLine.height / 2, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// continuous 风格圆角路径（cubic 近似 squircle；非官方素材/代码）。
    private static func continuousRoundedPath(rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        let r = max(0, min(cornerRadius, min(rect.width, rect.height) / 2))
        guard r > 0.5 else { return CGPath(rect: rect, transform: nil) }
        let k: CGFloat = 0.5522847498
        let c = r * (1 - k)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control1: CGPoint(x: rect.maxX - c, y: rect.minY), control2: CGPoint(x: rect.maxX, y: rect.minY + c))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control1: CGPoint(x: rect.maxX, y: rect.maxY - c), control2: CGPoint(x: rect.maxX - c, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control1: CGPoint(x: rect.minX + c, y: rect.maxY), control2: CGPoint(x: rect.minX, y: rect.maxY - c))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control1: CGPoint(x: rect.minX, y: rect.minY + c), control2: CGPoint(x: rect.minX + c, y: rect.minY))
        p.closeSubpath()
        return p
    }

    private static func fontWeightValue(_ raw: String?) -> NSFont.Weight {
        switch (raw ?? "semibold").lowercased() {
        case "regular": return .regular
        case "medium": return .medium
        case "bold": return .bold
        case "heavy": return .heavy
        default: return .semibold
        }
    }

    private static func drawText(_ annotation: Annotation, in ctx: CGContext, origin: CGPoint, opacity: Double) {
        let text = annotation.text ?? ""
        guard !text.isEmpty else { return }
        let fontSize = CGFloat(max(8, min(160, annotation.fontSize)))
        let color = AnnotationColor.nsColor(annotation.color, opacity: opacity, defaultColor: "blue")
        let weight = fontWeightValue(annotation.fontWeight)
        let paragraph = NSMutableParagraphStyle()
        switch annotation.alignment {
        case "center": paragraph.alignment = .center
        case "right": paragraph.alignment = .right
        default: paragraph.alignment = .left
        }
        paragraph.lineSpacing = CGFloat(annotation.lineSpacing ?? max(2, fontSize * 0.14))
        paragraph.lineBreakMode = .byWordWrapping

        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let wantsShadow = annotation.textShadow ?? true
        if wantsShadow {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = max(1, fontSize * 0.12)
            shadow.shadowOffset = CGSize(width: 0, height: max(1, fontSize * 0.06))
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45 * CGFloat(opacity))
            attributes[.shadow] = shadow
        }
        if let strokeWidth = annotation.textStrokeWidth, strokeWidth > 0.01 {
            attributes[.strokeWidth] = -Double(strokeWidth)
            let strokeRaw = annotation.textStrokeColor ?? annotation.backgroundColor ?? "black"
            attributes[.strokeColor] = AnnotationColor.nsColor(strokeRaw, opacity: opacity, defaultColor: "black")
        }
        let attributed = NSAttributedString(string: text, attributes: attributes)

        // 按框宽换行：显式 maxWidth > rect.width > 不限制（仅显式换行）。
        let explicitWidth = annotation.maxWidth ?? annotation.rect.map { Double($0.width) }
        let wrapWidth: CGFloat? = explicitWidth.flatMap { $0 > 1 ? CGFloat($0) : nil }
        let measured: CGSize
        if let wrapWidth {
            let bounds = attributed.boundingRect(
                with: CGSize(width: wrapWidth, height: 100_000),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            measured = CGSize(width: ceil(min(wrapWidth, max(1, bounds.width))), height: ceil(max(1, bounds.height)))
        } else if text.contains("\n") {
            let bounds = attributed.boundingRect(
                with: CGSize(width: 100_000, height: 100_000),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            measured = CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        } else {
            let size = attributed.size()
            measured = CGSize(width: ceil(size.width), height: ceil(size.height))
        }

        let hasBackground = (annotation.backgroundColor?.isEmpty == false) || annotation.material != nil
        let padding: CGFloat = hasBackground ? max(6, fontSize * 0.34) : 0
        let boxSize = CGSize(width: measured.width + padding * 2, height: measured.height + padding * 2)
        let anchor = local(annotation.points.first ?? CGPoint(x: annotation.rect?.minX ?? 0, y: annotation.rect?.minY ?? 0), origin: origin)
        var boxOrigin: CGPoint
        switch annotation.alignment {
        case "center": boxOrigin = CGPoint(x: anchor.x - boxSize.width / 2, y: anchor.y)
        case "right": boxOrigin = CGPoint(x: anchor.x - boxSize.width, y: anchor.y)
        default: boxOrigin = anchor
        }
        if hasBackground {
            let box = CGRect(origin: boxOrigin, size: boxSize)
            let corner = max(4, min(18, fontSize * 0.34))
            let material = (annotation.material ?? "solid").lowercased()
            drawTextBackground(annotation: annotation, material: material, rect: box, corner: corner, opacity: opacity, in: ctx)
        }
        let drawOrigin = CGPoint(x: boxOrigin.x + padding, y: boxOrigin.y + padding)
        let renderWidth = wrapWidth ?? measured.width
        let renderRect = CGRect(x: drawOrigin.x, y: drawOrigin.y, width: max(1, renderWidth), height: max(1, measured.height))
        drawAttributed(attributed, in: renderRect, in: ctx)
    }

    /// 文字背景圆角材质（玻璃/磨砂/实色；本地 CG 自绘近似）。
    private static func drawTextBackground(annotation: Annotation, material: String, rect: CGRect, corner: CGFloat, opacity: Double, in ctx: CGContext) {
        let rawColor = annotation.backgroundColor ?? (material == "light" ? "white" : "black")
        let base = AnnotationColor.nsColor(rawColor, opacity: opacity * 0.85, defaultColor: "black")
        let path = continuousRoundedPath(rect: rect, cornerRadius: corner)
        let space = CGColorSpaceCreateDeviceRGB()
        let alpha = CGFloat(base.alphaComponent)
        if material == "solid" {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: NSColor.black.withAlphaComponent(0.22 * alpha).cgColor)
            ctx.addPath(path)
            ctx.setFillColor(base.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            return
        }
        // glass / frosted / dark / light：投影 + 垂直渐变 + 内高光 + 细描边。
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 10, color: NSColor.black.withAlphaComponent(0.26 * alpha).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(base.withAlphaComponent(max(0.18, alpha * 0.72)).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let top = NSColor(calibratedWhite: 1, alpha: min(0.28, alpha * 0.36)).cgColor
        let bottom = NSColor(calibratedWhite: 0, alpha: min(0.42, max(0.10, alpha * 0.32))).cgColor
        if let gradient = CGGradient(colorsSpace: space, colors: [top, base.withAlphaComponent(max(0.25, alpha * 0.78)).cgColor, bottom] as CFArray, locations: [0, 0.45, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        }
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedWhite: 1, alpha: min(0.34, alpha * 0.42)).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    /// 使用当前 CGContext 绘制居中文字（badge 使用）。
    private static func drawCenteredText(_ text: String, center: CGPoint, fontSize: CGFloat, color: NSColor, in ctx: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        let origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        drawAttributed(attributed, at: origin, in: ctx)
    }

    private static func drawAttributed(_ attributed: NSAttributedString, at point: CGPoint, in ctx: CGContext) {
        let previous = NSGraphicsContext.current
        let nc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nc
        attributed.draw(at: point)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.current = previous
    }

    /// 按矩形范围绘制（支持按框宽自动换行与多行行距）。
    private static func drawAttributed(_ attributed: NSAttributedString, in rect: CGRect, in ctx: CGContext) {
        let previous = NSGraphicsContext.current
        let nc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nc
        attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.current = previous
    }

    private static func local(_ point: CGPoint, origin: CGPoint) -> CGPoint {
        CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    private static func local(_ rect: CGRect, origin: CGPoint) -> CGRect {
        CGRect(x: rect.minX - origin.x, y: rect.minY - origin.y, width: rect.width, height: rect.height)
    }
}
