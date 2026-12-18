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
        createdAt: Double = 0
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

/// 离屏/视图共用的批注渲染器。坐标：origin 为当前显示器左上角全局点；ctx 使用 y 向下坐标系（与 flipped NSView 一致）。
public enum AnnotationRenderer {
    public static func render(
        annotations: [Annotation],
        in ctx: CGContext,
        origin: CGPoint,
        canvasSize: CGSize,
        displayID: CGDirectDisplayID? = nil,
        globalOpacity: Double = 1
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
            let effectiveOpacity = max(0, min(1, annotation.opacity)) * max(0, min(1, globalOpacity))
            guard effectiveOpacity > 0.001 else { continue }
            ctx.saveGState()
            ctx.clip(to: canvasRect)
            draw(annotation, in: ctx, origin: origin, canvasRect: canvasRect, opacity: effectiveOpacity)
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

    private static func draw(_ annotation: Annotation, in ctx: CGContext, origin: CGPoint, canvasRect: CGRect, opacity: Double) {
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
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLength = max(10, CGFloat(annotation.lineWidth) * 3.5)
            let left = CGPoint(x: p2.x - headLength * cos(angle - .pi / 6), y: p2.y - headLength * sin(angle - .pi / 6))
            let right = CGPoint(x: p2.x - headLength * cos(angle + .pi / 6), y: p2.y - headLength * sin(angle + .pi / 6))
            ctx.move(to: p2)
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
                ctx.fillEllipse(in: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2))
            } else {
                ctx.move(to: pts[0])
                for p in pts.dropFirst() { ctx.addLine(to: p) }
                ctx.strokePath()
            }

        case .rect:
            guard let rect = annotation.rect else { return }
            let r = local(rect, origin: origin)
            ctx.setStrokeColor(AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue"))
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.setLineJoin(.round)
            ctx.stroke(r)

        case .ellipse:
            guard let rect = annotation.rect else { return }
            let r = local(rect, origin: origin)
            ctx.setStrokeColor(AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "blue"))
            ctx.setLineWidth(CGFloat(annotation.lineWidth))
            ctx.strokeEllipse(in: r)

        case .highlight:
            guard let rect = annotation.rect else { return }
            let r = local(rect, origin: origin)
            let color = AnnotationColor.cgColor(annotation.color, opacity: opacity * 0.35, defaultColor: "yellow")
            ctx.setFillColor(color)
            ctx.fill(r)

        case .spotlight:
            guard let rect = annotation.rect else { return }
            let hole = local(rect, origin: origin)
            let mask = AnnotationColor.cgColor(annotation.color, opacity: opacity, defaultColor: "black")
            ctx.setFillColor(mask)
            ctx.fill(canvasRect)
            ctx.setBlendMode(.clear)
            ctx.fill(hole)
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
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(CGFloat(opacity)).cgColor)
            ctx.setLineWidth(max(1, CGFloat(annotation.lineWidth) * 0.5))
            ctx.strokeEllipse(in: circle)
            let label = annotation.text ?? annotation.badgeNumber.map(String.init) ?? ""
            if !label.isEmpty {
                let fontSize = max(9, CGFloat(annotation.fontSize) * 0.52)
                drawCenteredText(label, center: c, fontSize: fontSize, color: NSColor.white.withAlphaComponent(CGFloat(opacity)), in: ctx)
            }
        }
    }

    private static func drawText(_ annotation: Annotation, in ctx: CGContext, origin: CGPoint, opacity: Double) {
        let text = annotation.text ?? ""
        guard !text.isEmpty else { return }
        let fontSize = CGFloat(max(8, min(160, annotation.fontSize)))
        let color = AnnotationColor.nsColor(annotation.color, opacity: opacity, defaultColor: "blue")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()
        let padding: CGFloat = annotation.backgroundColor == nil ? 0 : 6
        let boxSize = CGSize(width: textSize.width + padding * 2, height: textSize.height + padding * 2)
        let anchor = local(annotation.points.first ?? CGPoint(x: annotation.rect?.minX ?? 0, y: annotation.rect?.minY ?? 0), origin: origin)
        var boxOrigin: CGPoint
        switch annotation.alignment {
        case "center": boxOrigin = CGPoint(x: anchor.x - boxSize.width / 2, y: anchor.y)
        case "right": boxOrigin = CGPoint(x: anchor.x - boxSize.width, y: anchor.y)
        default: boxOrigin = anchor
        }
        if let background = annotation.backgroundColor, !background.isEmpty {
            let box = CGRect(origin: boxOrigin, size: boxSize)
            let bg = AnnotationColor.nsColor(background, opacity: opacity * 0.85, defaultColor: "black")
            ctx.setFillColor(bg.cgColor)
            let path = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        }
        let drawOrigin = CGPoint(x: boxOrigin.x + padding, y: boxOrigin.y + padding)
        drawAttributed(attributed, at: drawOrigin, in: ctx)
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

    private static func local(_ point: CGPoint, origin: CGPoint) -> CGPoint {
        CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    private static func local(_ rect: CGRect, origin: CGPoint) -> CGRect {
        CGRect(x: rect.minX - origin.x, y: rect.minY - origin.y, width: rect.width, height: rect.height)
    }
}
