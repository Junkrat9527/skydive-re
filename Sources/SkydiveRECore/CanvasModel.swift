import Foundation
import CoreGraphics

/// 画布显式几何（全局屏幕点，CoreGraphics 左上原点，可含负坐标/多屏）。
public struct CanvasGeometry: Codable, Equatable, Sendable {
    public var originX: Double
    public var originY: Double
    public var width: Double
    public var height: Double
    public var displayID: UInt32?

    public init(originX: Double, originY: Double, width: Double, height: Double, displayID: UInt32? = nil) {
        self.originX = originX.isFinite ? originX : 0
        self.originY = originY.isFinite ? originY : 0
        self.width = width.isFinite ? max(0, width) : 0
        self.height = height.isFinite ? max(0, height) : 0
        self.displayID = displayID
    }

    public init(origin: CGPoint, size: CGSize, displayID: UInt32? = nil) {
        self.init(originX: Double(origin.x), originY: Double(origin.y), width: Double(size.width), height: Double(size.height), displayID: displayID)
    }

    public init?(cgRect: CGRect, displayID: UInt32? = nil) {
        guard cgRect.width.isFinite, cgRect.height.isFinite, cgRect.width > 0, cgRect.height > 0 else { return nil }
        self.init(originX: Double(cgRect.minX), originY: Double(cgRect.minY), width: Double(cgRect.width), height: Double(cgRect.height), displayID: displayID)
    }

    public var cgRect: CGRect {
        CGRect(x: originX, y: originY, width: width, height: height)
    }

    public var size: CGSize { CGSize(width: width, height: height) }

    public var isValid: Bool {
        originX.isFinite && originY.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

/// 多画布描述（公开资料最多 32 个 canvas；本地 clean-room 模型，不依赖官方服务）。
/// 旧数据没有窗口几何/可见性字段时按「默认全屏覆盖层、可见」兼容解码。
public struct CanvasDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var createdAt: Double
    public var updatedAt: Double
    public var annotationCount: Int
    public var inkStrokeCount: Int
    /// 1-based 列表序号，便于 canvas 命令按序号引用。
    public var index: Int
    /// 独立窗口几何（全局 CG 屏幕点，左上原点）；缺省表示全屏覆盖层语义。
    public var originX: Double?
    public var originY: Double?
    public var width: Double?
    public var height: Double?
    public var displayID: UInt32?
    public var isVisible: Bool

    public init(
        id: UUID,
        title: String,
        createdAt: Double,
        updatedAt: Double,
        annotationCount: Int = 0,
        inkStrokeCount: Int = 0,
        index: Int = 1,
        originX: Double? = nil,
        originY: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        displayID: UInt32? = nil,
        isVisible: Bool = true
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.annotationCount = annotationCount
        self.inkStrokeCount = inkStrokeCount
        self.index = index
        self.originX = originX.flatMap { $0.isFinite ? $0 : nil }
        self.originY = originY.flatMap { $0.isFinite ? $0 : nil }
        self.width = width.flatMap { $0.isFinite ? $0 : nil }
        self.height = height.flatMap { $0.isFinite ? $0 : nil }
        self.displayID = displayID
        self.isVisible = isVisible
    }

    /// 显式独立窗口几何；未提供完整或非法的 origin/size 时返回 nil（按全屏覆盖层语义）。
    public var geometry: CanvasGeometry? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let ox = originX ?? 0
        let oy = originY ?? 0
        guard ox.isFinite, oy.isFinite, width.isFinite, height.isFinite else { return nil }
        return CanvasGeometry(originX: ox, originY: oy, width: width, height: height, displayID: displayID)
    }

    public var hasExplicitGeometry: Bool { geometry != nil }

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, annotationCount, inkStrokeCount, index
        case originX, originY, width, height, displayID, isVisible
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "画布"
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? createdAt
        annotationCount = try c.decodeIfPresent(Int.self, forKey: .annotationCount) ?? 0
        inkStrokeCount = try c.decodeIfPresent(Int.self, forKey: .inkStrokeCount) ?? 0
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 1
        let ox = try c.decodeIfPresent(Double.self, forKey: .originX)
        let oy = try c.decodeIfPresent(Double.self, forKey: .originY)
        let w = try c.decodeIfPresent(Double.self, forKey: .width)
        let h = try c.decodeIfPresent(Double.self, forKey: .height)
        originX = ox.flatMap { $0.isFinite ? $0 : nil }
        originY = oy.flatMap { $0.isFinite ? $0 : nil }
        width = w.flatMap { $0.isFinite ? $0 : nil }
        height = h.flatMap { $0.isFinite ? $0 : nil }
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(annotationCount, forKey: .annotationCount)
        try c.encode(inkStrokeCount, forKey: .inkStrokeCount)
        try c.encode(index, forKey: .index)
        try c.encodeIfPresent(originX, forKey: .originX)
        try c.encodeIfPresent(originY, forKey: .originY)
        try c.encodeIfPresent(width, forKey: .width)
        try c.encodeIfPresent(height, forKey: .height)
        try c.encodeIfPresent(displayID, forKey: .displayID)
        try c.encode(isVisible, forKey: .isVisible)
    }
}

/// 纯逻辑多画布集合：每个画布独立 AnnotationHistory（批注 + 墨迹 + 撤销/重做），
/// 最多 32 个；与批注控制器解耦，可离线自测。
public struct CanvasCollection: Equatable, Sendable {
    public static let maxCanvasCount = 32
    /// 默认画布固定 ID，便于测试/跨模块引用（不是官方协议字段）。
    public static let defaultCanvasID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private var order: [UUID]
    private var histories: [UUID: AnnotationHistory]
    private var descriptors: [UUID: CanvasDescriptor]
    public private(set) var currentID: UUID

    public init() {
        let now = Date().timeIntervalSince1970
        let id = CanvasCollection.defaultCanvasID
        self.order = [id]
        self.histories = [id: AnnotationHistory()]
        self.descriptors = [id: CanvasDescriptor(id: id, title: "画布 1", createdAt: now, updatedAt: now)]
        self.currentID = id
    }

    public var count: Int { order.count }
    public var isFull: Bool { order.count >= CanvasCollection.maxCanvasCount }
    public var currentHistory: AnnotationHistory {
        histories[currentID] ?? AnnotationHistory()
    }
    public var currentDescriptor: CanvasDescriptor {
        descriptors[currentID] ?? CanvasDescriptor(id: currentID, title: "画布", createdAt: 0, updatedAt: 0)
    }

    public func history(for id: UUID) -> AnnotationHistory? {
        histories[id]
    }

    public func descriptor(for id: UUID) -> CanvasDescriptor? {
        guard var descriptor = descriptors[id], let history = histories[id] else { return nil }
        descriptor.index = (order.firstIndex(of: id) ?? 0) + 1
        descriptor.annotationCount = history.document.annotations.count
        descriptor.inkStrokeCount = history.document.ink.strokes.count
        return descriptor
    }

    public func list() -> [CanvasDescriptor] {
        order.enumerated().compactMap { offset, id in
            guard var descriptor = descriptors[id], let history = histories[id] else { return nil }
            descriptor.index = offset + 1
            descriptor.annotationCount = history.document.annotations.count
            descriptor.inkStrokeCount = history.document.ink.strokes.count
            return descriptor
        }
    }

    /// 只返回当前可见的画布（保留 1-based 全量序号）。
    public func visibleCanvases() -> [CanvasDescriptor] {
        list().filter(\.isVisible)
    }

    public func isVisible(id: UUID) -> Bool {
        descriptors[id]?.isVisible ?? false
    }

    /// 创建画布（标题缺省为「画布 N」）；origin+size 显式给出时作为独立画布窗口几何。
    /// 达到 32 个上限返回 nil。
    @discardableResult
    public mutating func createCanvas(
        title: String? = nil,
        origin: CGPoint? = nil,
        size: CGSize? = nil,
        displayID: UInt32? = nil,
        visible: Bool = true,
        activate: Bool = true
    ) -> CanvasDescriptor? {
        guard !isFull else { return nil }
        let now = Date().timeIntervalSince1970
        let id = UUID()
        let trimmed = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "画布 \(order.count + 1)" : String(trimmed.prefix(80))
        let validSize = size.flatMap { $0.width.isFinite && $0.height.isFinite && $0.width >= 1 && $0.height >= 1 ? $0 : nil }
        let validOrigin = origin.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        var descriptor = CanvasDescriptor(
            id: id,
            title: resolvedTitle,
            createdAt: now,
            updatedAt: now,
            originX: validSize == nil ? nil : Double(validOrigin?.x ?? 0),
            originY: validSize == nil ? nil : Double(validOrigin?.y ?? 0),
            width: validSize.map { Double($0.width) },
            height: validSize.map { Double($0.height) },
            displayID: validSize == nil ? nil : displayID,
            isVisible: visible
        )
        order.append(id)
        histories[id] = AnnotationHistory()
        descriptor.index = order.count
        descriptors[id] = descriptor
        if activate { currentID = id }
        return descriptor
    }

    /// 按 UUID 或 1-based 序号解析画布 ID。
    public func resolveID(_ raw: String?) -> UUID? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let id = UUID(uuidString: trimmed), histories[id] != nil { return id }
        if trimmed.lowercased() == "current" || trimmed == "当前" { return currentID }
        if trimmed.lowercased() == "default" || trimmed == "默认" { return order.first }
        if let index = Int(trimmed), index >= 1, index <= order.count {
            return order[index - 1]
        }
        // 按标题匹配（精确、忽略大小写）。
        if let match = order.first(where: { descriptors[$0]?.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return match
        }
        return nil
    }

    @discardableResult
    public mutating func switchCanvas(id: UUID) -> Bool {
        guard histories[id] != nil else { return false }
        if currentID != id {
            currentID = id
            if var descriptor = descriptors[id] {
                descriptor.updatedAt = Date().timeIntervalSince1970
                descriptors[id] = descriptor
            }
        }
        return true
    }

    /// 更新独立窗口几何/可见性（nil 表示保留原值；origin 与 size 需成对给出）。
    @discardableResult
    public mutating func updateCanvas(
        id: UUID,
        originX: Double? = nil,
        originY: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        displayID: UInt32? = nil,
        isVisible: Bool? = nil,
        clearGeometry: Bool = false
    ) -> CanvasDescriptor? {
        guard var descriptor = descriptors[id], histories[id] != nil else { return nil }
        if clearGeometry {
            descriptor.originX = nil
            descriptor.originY = nil
            descriptor.width = nil
            descriptor.height = nil
            descriptor.displayID = nil
        } else {
            if let originX, let originY, originX.isFinite, originY.isFinite {
                descriptor.originX = originX
                descriptor.originY = originY
            }
            if let width, let height, width.isFinite, height.isFinite, width >= 1, height >= 1 {
                descriptor.width = width
                descriptor.height = height
            }
            if let displayID { descriptor.displayID = displayID }
        }
        if let isVisible { descriptor.isVisible = isVisible }
        descriptor.updatedAt = Date().timeIntervalSince1970
        descriptors[id] = descriptor
        return self.descriptor(for: id)
    }

    /// 用完整几何更新（geometry=nil 清除几何回到全屏覆盖层语义）。
    @discardableResult
    public mutating func updateCanvas(id: UUID, geometry: CanvasGeometry?, isVisible: Bool? = nil) -> CanvasDescriptor? {
        updateCanvasGeometry(id: id, geometry: geometry, isVisible: isVisible)
    }

    @discardableResult
    public mutating func updateCanvasGeometry(id: UUID, geometry: CanvasGeometry?, isVisible: Bool? = nil) -> CanvasDescriptor? {
        guard var descriptor = descriptors[id], histories[id] != nil else { return nil }
        if let geometry {
            descriptor.originX = geometry.originX
            descriptor.originY = geometry.originY
            descriptor.width = geometry.width
            descriptor.height = geometry.height
            descriptor.displayID = geometry.displayID
        } else {
            descriptor.originX = nil
            descriptor.originY = nil
            descriptor.width = nil
            descriptor.height = nil
            descriptor.displayID = nil
        }
        if let isVisible { descriptor.isVisible = isVisible }
        descriptor.updatedAt = Date().timeIntervalSince1970
        descriptors[id] = descriptor
        return self.descriptor(for: id)
    }

    @discardableResult
    public mutating func setVisible(id: UUID, _ visible: Bool) -> Bool {
        guard var descriptor = descriptors[id], histories[id] != nil else { return false }
        guard descriptor.isVisible != visible else { return true }
        descriptor.isVisible = visible
        descriptor.updatedAt = Date().timeIntervalSince1970
        descriptors[id] = descriptor
        return true
    }

    /// 删除画布（至少保留一个；删除当前画布时切到相邻画布）。
    @discardableResult
    public mutating func deleteCanvas(id: UUID) -> Bool {
        guard order.count > 1, let index = order.firstIndex(of: id), histories[id] != nil else { return false }
        order.remove(at: index)
        histories.removeValue(forKey: id)
        descriptors.removeValue(forKey: id)
        if currentID == id {
            let nextIndex = min(index, order.count - 1)
            currentID = order[nextIndex]
        }
        return true
    }

    /// 在指定画布（nil = 当前）上执行一次可撤销修改。
    @discardableResult
    public mutating func perform(on id: UUID? = nil, _ mutate: (inout AnnotationDocument) -> Void) -> Bool {
        let target = id ?? currentID
        guard var history = histories[target] else { return false }
        let changed = history.perform(mutate)
        histories[target] = history
        if changed, var descriptor = descriptors[target] {
            descriptor.updatedAt = Date().timeIntervalSince1970
            descriptors[target] = descriptor
        }
        return changed
    }

    @discardableResult
    public mutating func undo(on id: UUID? = nil) -> Bool {
        let target = id ?? currentID
        guard var history = histories[target] else { return false }
        let ok = history.undo()
        histories[target] = history
        return ok
    }

    @discardableResult
    public mutating func redo(on id: UUID? = nil) -> Bool {
        let target = id ?? currentID
        guard var history = histories[target] else { return false }
        let ok = history.redo()
        histories[target] = history
        return ok
    }

    /// 清空指定画布（nil = 当前）的批注与墨迹，保留画布本身与撤销能力。
    @discardableResult
    public mutating func clear(on id: UUID? = nil) -> Bool {
        perform(on: id) { doc in doc.clearAll() }
    }

    /// 清空所有画布内容（不删除画布，保留撤销能力）。
    @discardableResult
    public mutating func clearAllCanvases() -> Bool {
        var changed = false
        for id in order {
            if let history = histories[id], !history.document.isEmpty {
                _ = perform(on: id) { doc in doc.clearAll() }
                changed = true
            }
        }
        return changed
    }

    public var currentDocument: AnnotationDocument {
        currentHistory.document
    }

    /// 导出/调试快照：按列表顺序返回每个画布的标题与批注/墨迹数量。
    public func snapshot() -> [(id: UUID, title: String, annotations: Int, inkStrokes: Int)] {
        list().map { ($0.id, $0.title, $0.annotationCount, $0.inkStrokeCount) }
    }
}
