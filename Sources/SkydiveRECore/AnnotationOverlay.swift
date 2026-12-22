import Foundation
import AppKit
import CoreGraphics
import CoreImage

/// 批注动作执行目标协议：默认落到共享桌面覆盖层；离线自测可注入 fake 记录调用，不创建任何窗口。
public protocol AnnotationActionHandling: AnyObject {
    @discardableResult func annotationAdd(_ annotation: Annotation) -> Annotation
    @discardableResult func annotationRemove(idString: String) -> Bool
    @discardableResult func annotationUndo() -> Bool
    @discardableResult func annotationRedo() -> Bool
    func annotationClearAll()
    func annotationAddInkStroke(_ stroke: InkStroke)
    @discardableResult func annotationInvert(region: CGRect?) -> Bool
    @discardableResult func annotationAddArrow(from: CGPoint, to: CGPoint, color: String?, lineWidth: Double, opacity: Double) -> Annotation
    @discardableResult func annotationAddText(origin: CGPoint, text: String, color: String?, size: Int, background: String?, alignment: String, opacity: Double) -> Annotation
    // 以下为多画布/墨迹手势扩展能力；声明为协议要求以确保经 existential 调用时走真实实现（下方扩展提供默认实现保持旧 fake 兼容）。
    func annotationClearAnnotations(canvasID: String?)
    func annotationCurrentCanvas() -> CanvasDescriptor?
    func annotationCanvasErrorMessage() -> String?
    @discardableResult func annotationCreateCanvas(title: String?) -> CanvasDescriptor?
    @discardableResult func annotationCreateCanvas(title: String?, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32?) -> CanvasDescriptor?
    @discardableResult func annotationUpdateCanvas(id: String, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32?) -> CanvasDescriptor?
    @discardableResult func annotationSetCanvasVisible(id: String, visible: Bool) -> Bool
    @discardableResult func annotationSwitchCanvas(id: String) -> Bool
    @discardableResult func annotationDeleteCanvas(id: String) -> Bool
    func annotationListCanvases() -> [CanvasDescriptor]
    @discardableResult func annotationApplyInk(
        tool: String,
        gesture: String?,
        points: [CGPoint],
        color: String?,
        lineWidth: Double,
        opacity: Double,
        canvasID: String?
    ) -> Bool
}

/// 新增能力用默认实现保持已有 fake/旧实现兼容；共享覆盖层提供真实多画布/清空目标/墨迹手势。
public extension AnnotationActionHandling {
    func annotationClearAnnotations(canvasID: String?) {
        annotationClearAll()
    }

    func annotationCurrentCanvas() -> CanvasDescriptor? { annotationListCanvases().first }
    func annotationCanvasErrorMessage() -> String? { nil }

    @discardableResult
    func annotationCreateCanvas(title: String?) -> CanvasDescriptor? { nil }

    @discardableResult
    func annotationCreateCanvas(title: String?, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32?) -> CanvasDescriptor? {
        annotationCreateCanvas(title: title)
    }

    @discardableResult
    func annotationUpdateCanvas(id: String, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32?) -> CanvasDescriptor? { nil }

    @discardableResult
    func annotationSetCanvasVisible(id: String, visible: Bool) -> Bool { false }

    @discardableResult
    func annotationSwitchCanvas(id: String) -> Bool { false }

    @discardableResult
    func annotationDeleteCanvas(id: String) -> Bool { false }

    func annotationListCanvases() -> [CanvasDescriptor] { [] }

    @discardableResult
    func annotationApplyInk(
        tool: String,
        gesture: String?,
        points: [CGPoint],
        color: String?,
        lineWidth: Double,
        opacity: Double,
        canvasID: String?
    ) -> Bool {
        guard !points.isEmpty || InkGesture(raw: gesture) == .clear || InkGesture(raw: gesture) == .paste else { return false }
        let resolvedTool = InkTool.normalized(tool)
        let stroke = InkStroke(
            tool: resolvedTool,
            color: color ?? (resolvedTool == .eraser ? "white" : "cyan"),
            width: lineWidth,
            points: InkPressureSynthesizer.synthesize(points: points, baseWidth: lineWidth)
        )
        annotationAddInkStroke(stroke)
        return true
    }
}

/// 桌面批注/反色覆盖层：无边框、鼠标穿透、不抢焦点；使用公开 AppKit/CoreAnimation/CoreImage API。
/// 支持形状/文字/序号/高亮/路径/聚光/暗化/反色、多显示器归属、撤销重做、清空、按 id 删除、层级顺序与可选自动淡出/清除。
public final class AnnotationOverlayController: @unchecked Sendable, AnnotationActionHandling {
    public static let shared = AnnotationOverlayController()

    private var canvases = CanvasCollection()
    private var lastCanvasError: String?
    /// 墨迹手势会话状态（down/on -> hold/move -> lift/off）与剪贴板/选择集。
    private var pendingInkStroke: InkStroke?
    private var inkClipboard: [InkStroke] = []
    private var selectedInkIDs: Set<UUID> = []
    /// 流式 Update 临时预览层：只显示，不计入历史/撤销/保存；ready/cancel 后必须清除。
    private var transientPreviews: [String: [Annotation]] = [:]
    private var transientPreviewOrder: [String] = []
    private var transientPreviewCanvas: [String: UUID] = [:]
    private var inkReplayProgress: Double?
    private var inkReplayCanvasID: UUID?
    private var replayTimer: Timer?
    /// 新批注出现动画起始时间（本地克制淡入/缩放，不影响状态机）。
    private var appearStartByID: [UUID: TimeInterval] = [:]
    private var appearTimer: Timer?
    /// 独立画布窗口管理器（显式 origin/size 的画布使用独立 NSPanel；屏幕覆盖层仅渲染无几何/全屏画布）。
    private var canvasWindows = CanvasWindowManager()
    private var invertImage: CGImage?
    private var invertDisplayID: CGDirectDisplayID?
    private var invertBounds: CGRect?
    private var invertRegion: CGRect?
    private var panels: [AnnotationPanel] = []
    private var globalRenderOpacity: Double = 1
    private var autoClearTimer: Timer?
    private var autoFadeTimer: Timer?
    private var fadeTimer: Timer?
    private let stateQueue = DispatchQueue(label: "io.github.cleanroom.skydive-re.annotation")

    /// 可注入：显示器列表、选中显示器与设置读取（默认走公开 CG 枚举/设置文件）。
    public var displayProvider: () -> [DisplayInfo] = { ScreenCaptureService.onlineDisplays() }
    public var selectedDisplayIDProvider: () -> CGDirectDisplayID? = {
        ScreenCaptureService.resolveDisplay()?.displayID ?? ScreenCaptureService.mainDisplayID()
    }
    public var settingsProvider: () -> SkydiveRESettings = { SettingsStore().settings }

    private init() {
        canvasWindows.onRequestClose = { [weak self] id in
            self?.setCanvasVisible(canvasID: id.uuidString, visible: false)
        }
        canvasWindows.onGeometryChange = { [weak self] id, geometry in
            self?.updateCanvasGeometry(id: id, geometry: geometry)
        }
    }

    // MARK: - 兼容旧 API

    @discardableResult
    public func addArrow(from: CGPoint, to: CGPoint, color: String?) -> Annotation {
        addAnnotation(Annotation(kind: .arrow, points: [from, to], color: color))
    }

    @discardableResult
    public func addText(origin: CGPoint, text: String, color: String?, size: Int) -> Annotation {
        addAnnotation(Annotation(kind: .text, points: [origin], text: text, color: color, fontSize: size))
    }

    @discardableResult
    public func addText(origin: CGPoint, text: String, color: String?, size: Int, background: String?, alignment: String, opacity: Double) -> Annotation {
        addAnnotation(Annotation(kind: .text, points: [origin], text: text, color: color, opacity: opacity, fontSize: size, backgroundColor: background, alignment: alignment))
    }

    /// 添加笔触（钢笔/荧光笔/橡皮）；公开 CoreGraphics 自绘，不依赖第三方私有资源。
    public func addInkStroke(_ stroke: InkStroke) {
        stateQueue.sync {
            _ = canvases.perform { $0.ink.add(stroke) }
            inkReplayProgress = nil
        }
        scheduleAutoDismissIfNeeded()
        rebuildPanels()
    }

    /// 从 JSON 恢复墨迹文档（用于回放/保存）。
    public func loadInkDocument(_ document: InkDocument) {
        stateQueue.sync {
            _ = canvases.perform { $0.ink = document }
            inkReplayProgress = nil
        }
        rebuildPanels()
    }

    public var inkDocument: InkDocument {
        stateQueue.sync { canvases.currentHistory.document.ink }
    }

    public var annotations: [Annotation] {
        stateQueue.sync { canvases.currentHistory.document.orderedAnnotations }
    }

    public var canUndoAnnotation: Bool { stateQueue.sync { canvases.currentHistory.canUndo } }
    public var canRedoAnnotation: Bool { stateQueue.sync { canvases.currentHistory.canRedo } }

    // MARK: - 多画布 API（clean-room，公开线索最多 32 canvas；非官方服务）

    public var currentCanvasID: UUID { stateQueue.sync { canvases.currentID } }
    public var currentCanvasDescriptor: CanvasDescriptor { stateQueue.sync { canvases.currentDescriptor } }
    public var lastCanvasErrorMessage: String? { stateQueue.sync { lastCanvasError } }

    @discardableResult
    public func createCanvas(
        title: String? = nil,
        origin: CGPoint? = nil,
        size: CGSize? = nil,
        displayID: UInt32? = nil,
        visible: Bool = true
    ) -> CanvasDescriptor? {
        let created: CanvasDescriptor? = stateQueue.sync { () -> CanvasDescriptor? in
            guard let descriptor = canvases.createCanvas(title: title, origin: origin, size: size, displayID: displayID, visible: visible, activate: true) else {
                lastCanvasError = "最多支持 \(CanvasCollection.maxCanvasCount) 个画布，已达到上限"
                return nil
            }
            lastCanvasError = nil
            transientPreviews.removeAll()
            transientPreviewOrder.removeAll()
            transientPreviewCanvas.removeAll()
            inkReplayProgress = nil
            inkReplayCanvasID = nil
            appearStartByID.removeAll()
            return descriptor
        }
        if created != nil { rebuildPanels() }
        return created
    }

    /// 更新画布独立窗口几何/可见性（canvasID 支持 UUID / 序号 / 标题）；geometry=nil 回到全屏覆盖层语义。
    @discardableResult
    public func updateCanvasGeometry(canvasID: String, geometry: CanvasGeometry?, isVisible: Bool? = nil) -> CanvasDescriptor? {
        let updated: CanvasDescriptor? = stateQueue.sync {
            guard let target = canvases.resolveID(canvasID) else {
                lastCanvasError = "找不到画布：\(canvasID)"
                return nil
            }
            let descriptor = canvases.updateCanvasGeometry(id: target, geometry: geometry, isVisible: isVisible)
            lastCanvasError = descriptor == nil ? "更新画布失败：\(canvasID)" : nil
            return descriptor
        }
        if updated != nil { rebuildPanels() }
        return updated
    }

    @discardableResult
    public func updateCanvasGeometry(id: UUID, geometry: CanvasGeometry?) -> CanvasDescriptor? {
        let updated: CanvasDescriptor? = stateQueue.sync {
            let descriptor = canvases.updateCanvasGeometry(id: id, geometry: geometry)
            lastCanvasError = descriptor == nil ? "找不到画布：\(id.uuidString)" : nil
            return descriptor
        }
        if updated != nil { rebuildPanels() }
        return updated
    }

    /// 局部更新画布几何（origin/size 成对生效；nil 保持原值）。
    @discardableResult
    public func updateCanvasGeometry(canvasID: String, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32? = nil) -> CanvasDescriptor? {
        var requestedGeometry: CanvasGeometry?
        if let width, let height, width.isFinite, height.isFinite, width >= 1, height >= 1 {
            requestedGeometry = CanvasGeometry(originX: originX ?? 0, originY: originY ?? 0, width: width, height: height, displayID: displayID)
        }
        if requestedGeometry == nil, originX == nil, originY == nil, width == nil, height == nil {
            return nil
        }
        let updated: CanvasDescriptor? = stateQueue.sync {
            guard let target = canvases.resolveID(canvasID) else {
                lastCanvasError = "找不到画布：\(canvasID)"
                return nil
            }
            guard let current = canvases.descriptor(for: target) else {
                lastCanvasError = "找不到画布：\(canvasID)"
                return nil
            }
            var descriptor: CanvasDescriptor?
            if let requestedGeometry {
                descriptor = canvases.updateCanvasGeometry(id: target, geometry: requestedGeometry)
            } else if let originX, let originY, originX.isFinite, originY.isFinite {
                // 仅移动：沿用现有尺寸（没有尺寸时无法形成独立窗口几何）。
                if let w = current.width, let h = current.height {
                    descriptor = canvases.updateCanvasGeometry(id: target, geometry: CanvasGeometry(originX: originX, originY: originY, width: w, height: h, displayID: displayID ?? current.displayID))
                } else {
                    descriptor = canvases.updateCanvas(id: target, originX: originX, originY: originY, displayID: displayID)
                }
            }
            lastCanvasError = descriptor == nil ? "更新画布失败：\(canvasID)" : nil
            return descriptor
        }
        if updated != nil { rebuildPanels() }
        return updated
    }

    @discardableResult
    public func setCanvasVisible(canvasID: String, visible: Bool) -> Bool {
        let ok: Bool = stateQueue.sync {
            guard let target = canvases.resolveID(canvasID) else {
                lastCanvasError = "找不到画布：\(canvasID)"
                return false
            }
            let result = canvases.setVisible(id: target, visible)
            lastCanvasError = result ? nil : "设置画布可见性失败：\(canvasID)"
            return result
        }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func setCanvasVisible(id: UUID, visible: Bool) -> Bool {
        setCanvasVisible(canvasID: id.uuidString, visible: visible)
    }

    public func visibleCanvases() -> [CanvasDescriptor] {
        stateQueue.sync { canvases.visibleCanvases() }
    }

    public func listCanvases() -> [CanvasDescriptor] {
        stateQueue.sync { canvases.list() }
    }

    @discardableResult
    public func switchCanvas(id: String) -> Bool {
        let ok: Bool = stateQueue.sync {
            guard let target = canvases.resolveID(id) else {
                lastCanvasError = "找不到画布：\(id)"
                return false
            }
            guard canvases.switchCanvas(id: target) else {
                lastCanvasError = "切换画布失败：\(id)"
                return false
            }
            lastCanvasError = nil
            transientPreviews.removeAll()
            transientPreviewOrder.removeAll()
            transientPreviewCanvas.removeAll()
            inkReplayProgress = nil
            inkReplayCanvasID = nil
            pendingInkStroke = nil
            selectedInkIDs.removeAll()
            return true
        }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func deleteCanvas(id: String) -> Bool {
        let ok: Bool = stateQueue.sync {
            guard let target = canvases.resolveID(id) else {
                lastCanvasError = "找不到画布：\(id)"
                return false
            }
            let deleted = canvases.deleteCanvas(id: target)
            if !deleted { lastCanvasError = "至少保留一个画布，或无法删除：\(id)" }
            return deleted
        }
        if ok { rebuildPanels() }
        return ok
    }

    /// 只清空当前/指定画布（clean-room 语义：明确区分当前画布与全部画布）。
    @discardableResult
    public func clearAnnotations(canvasID: String? = nil) -> Bool {
        var cleared = false
        stateQueue.sync {
            let target: UUID?
            if let canvasID = canvasID?.trimmingCharacters(in: .whitespacesAndNewlines), !canvasID.isEmpty {
                guard let resolved = canvases.resolveID(canvasID) else {
                    lastCanvasError = "找不到画布：\(canvasID)"
                    return
                }
                target = resolved
            } else {
                target = nil
            }
            let targetID = target ?? canvases.currentID
            _ = canvases.clear(on: targetID)
            // 目标存在即视为执行成功（空画布清理也是成功的 no-op），无效 canvas_id 才失败。
            cleared = canvases.history(for: targetID) != nil
            lastCanvasError = nil
            // 清理目标画布的临时预览与出现动画状态（不影响其他画布预览）。
            for key in transientPreviewOrder where transientPreviewCanvas[key] == targetID {
                transientPreviews.removeValue(forKey: key)
                transientPreviewCanvas.removeValue(forKey: key)
            }
            transientPreviewOrder.removeAll { transientPreviews[$0] == nil }
            for annotation in canvases.history(for: targetID)?.document.annotations ?? [] {
                appearStartByID.removeValue(forKey: annotation.id)
            }
            appearStartByID = appearStartByID.filter { (id: UUID, _: TimeInterval) in
                canvases.list().contains { desc in
                    canvases.history(for: desc.id)?.document.annotations.contains { $0.id == id } ?? false
                }
            }
            if target == nil || target == canvases.currentID {
                inkReplayProgress = nil
                inkReplayCanvasID = nil
                pendingInkStroke = nil
                selectedInkIDs.removeAll()
                invertImage = nil
                invertDisplayID = nil
                invertBounds = nil
                invertRegion = nil
            }
        }
        if cleared { rebuildPanels() }
        return cleared
    }

    /// 清空所有画布内容但保留画布列表（供重置/调试）。
    @discardableResult
    public func clearAllCanvases() -> Bool {
        let changed: Bool = stateQueue.sync {
            let result = canvases.clearAllCanvases()
            transientPreviews.removeAll()
            transientPreviewOrder.removeAll()
            transientPreviewCanvas.removeAll()
            appearStartByID.removeAll()
            inkReplayProgress = nil
            inkReplayCanvasID = nil
            return result
        }
        if changed { rebuildPanels() }
        return changed
    }

    // MARK: - 富批注 API

    @discardableResult
    public func addAnnotation(_ annotation: Annotation, canvasID: String? = nil) -> Annotation {
        var prepared = annotation.normalized()
        if prepared.displayID == nil {
            let displays = displayProvider()
            if prepared.kind == .dim && prepared.rect == nil {
                prepared.displayID = selectedDisplayIDProvider()
            } else {
                prepared.displayID = AnnotationDisplayResolver.displayID(for: prepared, displays: displays)
                if prepared.displayID == nil && displays.isEmpty {
                    prepared.displayID = selectedDisplayIDProvider()
                }
            }
        }
        let stored: Annotation = stateQueue.sync {
            var result = prepared
            var target: UUID?
            if let canvasID = canvasID?.trimmingCharacters(in: .whitespacesAndNewlines), !canvasID.isEmpty {
                target = canvases.resolveID(canvasID)
                if target == nil {
                    lastCanvasError = "找不到画布：\(canvasID)"
                    target = canvases.currentID
                } else {
                    lastCanvasError = nil
                }
            }
            _ = canvases.perform(on: target) { doc in
                result = doc.append(prepared)
            }
            return result
        }
        beginAppearAnimation(for: stored.id)
        scheduleAutoDismissIfNeeded()
        rebuildPanels()
        return stored
    }

    private func beginAppearAnimation(for id: UUID) {
        let now = Date().timeIntervalSince1970
        stateQueue.sync { appearStartByID[id] = now }
        DispatchQueue.main.async { [weak self] in
            self?.startAppearTimerIfNeeded()
        }
    }

    private func startAppearTimerIfNeeded() {
        guard appearTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = Date().timeIntervalSince1970
            let active = self.stateQueue.sync { () -> Bool in
                for (id, start) in self.appearStartByID where now - start >= 0.22 {
                    self.appearStartByID.removeValue(forKey: id)
                }
                return !self.appearStartByID.isEmpty
            }
            self.rebuildPanels()
            if !active {
                timer.invalidate()
                if self.appearTimer === timer { self.appearTimer = nil }
                self.rebuildPanels()
            }
        }
        appearTimer = timer
    }

    @discardableResult
    public func removeAnnotation(idString: String) -> Bool {
        let removed = stateQueue.sync { canvases.perform { doc in _ = doc.removeAnnotation(idString: idString) } }
        if removed { rebuildPanels() }
        return removed
    }

    @discardableResult
    public func removeAnnotation(id: UUID) -> Bool {
        let removed = stateQueue.sync { canvases.perform { doc in _ = doc.removeAnnotation(id: id) } }
        if removed { rebuildPanels() }
        return removed
    }

    @discardableResult
    public func undoAnnotation() -> Bool {
        let ok = stateQueue.sync { canvases.undo() }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func redoAnnotation() -> Bool {
        let ok = stateQueue.sync { canvases.redo() }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func bringAnnotationToFront(id: UUID) -> Bool {
        let ok = stateQueue.sync { canvases.perform { doc in _ = doc.bringToFront(id: id) } }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func sendAnnotationToBack(id: UUID) -> Bool {
        let ok = stateQueue.sync { canvases.perform { doc in _ = doc.sendToBack(id: id) } }
        if ok { rebuildPanels() }
        return ok
    }

    public func clearInk() {
        stateQueue.sync {
            _ = canvases.perform { $0.ink.clear() }
            inkReplayProgress = nil
            pendingInkStroke = nil
            selectedInkIDs.removeAll()
        }
        rebuildPanels()
    }

    /// 墨迹工具/手势统一入口（决定提交/擦除/剪贴/移动/清空/撤销等）。
    @discardableResult
    public func applyInk(
        tool: String,
        gesture: String?,
        points: [CGPoint],
        color: String?,
        lineWidth: Double,
        opacity: Double,
        canvasID: String? = nil
    ) -> Bool {
        let resolvedTool = InkTool.normalized(tool)
        let parsedGesture = InkGesture(raw: gesture) ?? .stroke
        var changed = false
        var handled = false
        var needRebuild = false
        stateQueue.sync {
            let target: UUID?
            if let canvasID = canvasID?.trimmingCharacters(in: .whitespacesAndNewlines), !canvasID.isEmpty {
                guard let resolved = canvases.resolveID(canvasID) else {
                    lastCanvasError = "找不到画布：\(canvasID)"
                    return
                }
                target = resolved
            } else {
                target = nil
            }
            let radius = max(12, lineWidth * 2.5)
            let safeWidth = max(0.5, min(64, lineWidth.isFinite ? lineWidth : 4))
            let strokeColor = color ?? (resolvedTool == .eraser ? "white" : "cyan")
            // 模型 ink 输入只有坐标；由采样间距推导压力/时间（不再一律 0.5）。
            let inkPoints = InkPressureSynthesizer.synthesize(points: points, baseWidth: safeWidth)

            func selectedIDs(in document: AnnotationDocument) -> Set<UUID> {
                if !selectedInkIDs.isEmpty { return selectedInkIDs }
                var ids: Set<UUID> = []
                for p in points {
                    ids.formUnion(document.ink.strokeIDs(near: p, radius: radius))
                }
                return ids
            }

            if parsedGesture == .undo || parsedGesture == .redo {
                let ok = parsedGesture == .undo ? canvases.undo(on: target) : canvases.redo(on: target)
                changed = ok
                needRebuild = ok
                return
            }

            if parsedGesture == .copy {
                let doc = target.flatMap { canvases.history(for: $0)?.document } ?? canvases.currentDocument
                let ids = selectedIDs(in: doc)
                let copied = doc.ink.strokes.filter { ids.contains($0.id) }
                if !copied.isEmpty {
                    inkClipboard = copied
                    handled = true
                }
                needRebuild = false
                return
            }

            changed = canvases.perform(on: target) { doc in
                switch parsedGesture {
                case .clear:
                    doc.ink.clear()
                    pendingInkStroke = nil
                    selectedInkIDs.removeAll()
                case .paste:
                    guard !inkClipboard.isEmpty else { return }
                    var offset = CGPoint.zero
                    if let targetPoint = points.first, let sourcePoint = inkClipboard.first?.points.first {
                        offset = CGPoint(x: targetPoint.x - CGFloat(sourcePoint.x), y: targetPoint.y - CGFloat(sourcePoint.y))
                    }
                    _ = doc.ink.paste(inkClipboard, offset: offset)
                case .select:
                    let ids = Set(points.flatMap { doc.ink.strokeIDs(near: $0, radius: radius) })
                    selectedInkIDs = ids
                    handled = true
                case .undo, .redo:
                    return
                case .copy:
                    break
                case .cut:
                    let ids = selectedIDs(in: doc)
                    let cut = doc.ink.cut(ids: ids)
                    if !cut.isEmpty { inkClipboard = cut }
                    selectedInkIDs.removeAll()
                case .move:
                    let ids = selectedIDs(in: doc)
                    guard !ids.isEmpty, !points.isEmpty else { return }
                    let delta: CGPoint
                    if points.count >= 2, let first = points.first, let last = points.last {
                        delta = CGPoint(x: last.x - first.x, y: last.y - first.y)
                    } else {
                        delta = points[0]
                    }
                    _ = doc.ink.move(ids: ids, dx: Double(delta.x), dy: Double(delta.y))
                case .erase:
                    if !points.isEmpty {
                        for p in points { _ = doc.ink.erase(near: p, radius: radius) }
                    } else if !selectedInkIDs.isEmpty {
                        _ = doc.ink.cut(ids: selectedInkIDs)
                    }
                    selectedInkIDs.removeAll()
                case .down, .on:
                    guard !inkPoints.isEmpty else { return }
                    pendingInkStroke = InkStroke(tool: resolvedTool == .eraser ? .pen : resolvedTool, color: strokeColor, width: safeWidth, points: inkPoints)
                    handled = true
                case .hold:
                    // 进行中的多点笔迹累计（move 已在上面按选择移动处理）。
                    guard !inkPoints.isEmpty else { return }
                    if pendingInkStroke == nil {
                        pendingInkStroke = InkStroke(tool: resolvedTool == .eraser ? .pen : resolvedTool, color: strokeColor, width: safeWidth, points: inkPoints)
                    } else {
                        pendingInkStroke?.points.append(contentsOf: inkPoints)
                    }
                    handled = true
                case .lift, .off:
                    guard !inkPoints.isEmpty else {
                        if let pending = pendingInkStroke, !pending.points.isEmpty {
                            doc.ink.add(pending)
                        }
                        pendingInkStroke = nil
                        return
                    }
                    var stroke = pendingInkStroke ?? InkStroke(tool: resolvedTool == .eraser ? .pen : resolvedTool, color: strokeColor, width: safeWidth, points: [])
                    stroke.points.append(contentsOf: inkPoints)
                    pendingInkStroke = nil
                    if resolvedTool == .eraser {
                        doc.ink.add(InkStroke(tool: .eraser, color: strokeColor, width: safeWidth, points: stroke.points))
                    } else {
                        doc.ink.add(stroke)
                    }
                case .stroke:
                    guard !inkPoints.isEmpty else { return }
                    let stroke = InkStroke(tool: resolvedTool == .eraser ? .eraser : resolvedTool, color: strokeColor, width: safeWidth, points: inkPoints)
                    if stroke.isEraser && parsedGesture == .stroke {
                        // 橡皮直接擦除；保留笔迹文档的确定性行为。
                        doc.ink.add(stroke)
                    } else if resolvedTool == .eraser {
                        for p in points { _ = doc.ink.erase(near: p, radius: radius) }
                    } else {
                        doc.ink.add(stroke)
                    }
                }
            }
            if changed {
                inkReplayProgress = nil
                pendingInkStroke = parsedGesture == .down || parsedGesture == .on || parsedGesture == .hold ? pendingInkStroke : nil
            }
            if changed || handled {
                lastCanvasError = nil
                needRebuild = needRebuild || changed
            }
        }
        if needRebuild { rebuildPanels() }
        return changed || handled
    }

    // MARK: - 笔迹回放库

    @discardableResult
    public func saveInkSession(name: String? = nil, library: InkLibrary = InkLibrary()) -> InkSession? {
        library.save(document: inkDocument, name: name)
    }

    public func listInkSessions(library: InkLibrary = InkLibrary()) -> [InkSession] {
        library.list()
    }

    @discardableResult
    public func loadInkSession(id: UUID, library: InkLibrary = InkLibrary()) -> Bool {
        guard let session = library.load(id: id) else { return false }
        loadInkDocument(session.document)
        return true
    }

    @discardableResult
    public func deleteInkSession(id: UUID, library: InkLibrary = InkLibrary()) -> Bool {
        library.delete(id: id)
    }

    @discardableResult
    public func clearInkSessions(library: InkLibrary = InkLibrary()) -> Int {
        library.clear()
    }

    // MARK: - 回放

    /// 按时间顺序回放全部墨迹（默认总时长，至少 0.4s）；timelineProgress 逐帧更新。
    public func replayInk() {
        let (total, replayID) = stateQueue.sync { () -> (Double, UUID) in
            let doc = canvases.currentHistory.document.ink
            return (max(0.4, doc.totalDuration), canvases.currentID)
        }
        stateQueue.sync {
            inkReplayProgress = 0
            inkReplayCanvasID = replayID
        }
        rebuildPanels()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.replayTimer?.invalidate()
            let start = Date()
            self.replayTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                let progress = min(1, Date().timeIntervalSince(start) / total)
                self.stateQueue.sync { self.inkReplayProgress = progress }
                self.rebuildPanels()
                if progress >= 1 {
                    timer.invalidate()
                    self.stateQueue.sync {
                        self.inkReplayProgress = nil
                        self.inkReplayCanvasID = nil
                    }
                    self.rebuildPanels()
                }
            }
        }
    }

    public func stopInkReplay() {
        if Thread.isMainThread {
            replayTimer?.invalidate()
            replayTimer = nil
        } else {
            DispatchQueue.main.sync {
                self.replayTimer?.invalidate()
                self.replayTimer = nil
            }
        }
        stateQueue.sync {
            inkReplayProgress = nil
            inkReplayCanvasID = nil
        }
        rebuildPanels()
    }

    /// 按步逐步显示（step = 0...strokes.count）；基于当前回放暂定总时长映射到 timelineProgress。
    public func showInkStep(_ step: Int) {
        let (progress, strokes) = stateQueue.sync { () -> (Double, Int) in
            let doc = canvases.currentHistory.document.ink
            return (doc.replayProgress(atStep: step), doc.strokes.count)
        }
        _ = strokes
        stateQueue.sync {
            inkReplayProgress = progress
            inkReplayCanvasID = canvases.currentID
        }
        rebuildPanels()
        if progress >= 1 {
            DispatchQueue.main.async { [weak self] in
                self?.stateQueue.sync {
                    self?.inkReplayProgress = nil
                    self?.inkReplayCanvasID = nil
                }
                self?.rebuildPanels()
            }
        }
    }

    // MARK: - 反色

    /// 捕获当前选中的显示器（按设置：跟随鼠标/指定 UUID/主屏）并显示反色覆盖层；rect 为 nil 时整屏反色。
    @discardableResult
    public func invert(region: CGRect? = nil, request: DisplaySelectionRequest? = nil) -> Bool {
        guard let full = ScreenCaptureService.captureFullCGImageSync(request: request) else { return false }
        guard let inverted = AnnotationOverlayController.invertedImage(full.image) else { return false }
        stateQueue.sync {
            invertImage = inverted
            invertDisplayID = full.displayID
            invertBounds = full.bounds
            invertRegion = region
        }
        rebuildPanels()
        return true
    }

    public func clearInverted() {
        stateQueue.sync {
            invertImage = nil
            invertDisplayID = nil
            invertBounds = nil
            invertRegion = nil
        }
        rebuildPanels()
    }

    public func clearAll() {
        cancelAutoDismiss()
        if Thread.isMainThread {
            replayTimer?.invalidate()
            replayTimer = nil
        } else {
            DispatchQueue.main.sync {
                self.replayTimer?.invalidate()
                self.replayTimer = nil
            }
        }
        stateQueue.sync {
            _ = canvases.clear(on: nil)
            transientPreviews.removeAll()
            transientPreviewOrder.removeAll()
            transientPreviewCanvas.removeAll()
            appearStartByID.removeAll()
            inkReplayProgress = nil
            inkReplayCanvasID = nil
            pendingInkStroke = nil
            selectedInkIDs.removeAll()
            invertImage = nil
            invertDisplayID = nil
            invertBounds = nil
            invertRegion = nil
        }
        rebuildPanels()
    }

    public var annotationCount: Int {
        stateQueue.sync { canvases.currentHistory.document.annotations.count + canvases.currentHistory.document.ink.strokes.count }
    }

    // MARK: - 流式 Update 临时预览

    /// 更新某个 Update id 的临时预览批注；不进入历史、不可撤销、不保存。
    /// canvasID 指定预览落到哪块画布（nil 使用当前画布；与旧调用兼容）。
    public func setTransientPreview(id: String, annotations: [Annotation], canvasID: String? = nil) {
        stateQueue.sync {
            if annotations.isEmpty {
                transientPreviews.removeValue(forKey: id)
                transientPreviewOrder.removeAll { $0 == id }
                transientPreviewCanvas.removeValue(forKey: id)
            } else {
                transientPreviews[id] = annotations.map { $0.normalized() }
                if !transientPreviewOrder.contains(id) { transientPreviewOrder.append(id) }
                if let canvasID = canvasID?.trimmingCharacters(in: .whitespacesAndNewlines), !canvasID.isEmpty {
                    if let resolved = canvases.resolveID(canvasID) {
                        transientPreviewCanvas[id] = resolved
                        lastCanvasError = nil
                    } else {
                        transientPreviewCanvas[id] = canvases.currentID
                        lastCanvasError = "找不到画布：\(canvasID)"
                    }
                } else {
                    transientPreviewCanvas[id] = canvases.currentID
                }
            }
        }
        rebuildPanels()
    }

    public func clearTransientPreview(id: String) {
        let changed: Bool = stateQueue.sync {
            let removed = transientPreviews.removeValue(forKey: id) != nil
            transientPreviewOrder.removeAll { $0 == id }
            transientPreviewCanvas.removeValue(forKey: id)
            return removed
        }
        if changed { rebuildPanels() }
    }

    public func clearAllTransientPreviews() {
        let changed: Bool = stateQueue.sync {
            let had = !transientPreviews.isEmpty
            transientPreviews.removeAll()
            transientPreviewOrder.removeAll()
            transientPreviewCanvas.removeAll()
            return had
        }
        if changed { rebuildPanels() }
    }

    public var transientPreviewCount: Int {
        stateQueue.sync { transientPreviewOrder.reduce(0) { $0 + (transientPreviews[$1]?.count ?? 0) } }
    }

    public var transientPreviewIDs: [String] {
        stateQueue.sync { transientPreviewOrder }
    }

    // MARK: - 自动淡出/自动清除（可选设置）

    private func scheduleAutoDismissIfNeeded() {
        let settings = settingsProvider()
        let fade = settings.annotationAutoFadeSeconds
        let clear = settings.annotationAutoClearSeconds
        guard fade > 0 || clear > 0 else {
            cancelAutoDismiss()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cancelAutoDismiss()
            self.globalRenderOpacity = 1
            self.rebuildPanels()
            if clear > 0 {
                let timer = Timer.scheduledTimer(withTimeInterval: min(clear, 3600), repeats: false) { [weak self] _ in
                    self?.clearAll()
                }
                self.autoClearTimer = timer
            }
            if fade > 0 {
                let timer = Timer.scheduledTimer(withTimeInterval: min(fade, 3600), repeats: false) { [weak self] _ in
                    self?.startFadeOut()
                }
                self.autoFadeTimer = timer
            }
        }
    }

    private func startFadeOut() {
        fadeTimer?.invalidate()
        let steps = 12
        var index = 0
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            index += 1
            let alpha = max(0, 1 - Double(index) / Double(steps))
            self.stateQueue.sync { self.globalRenderOpacity = alpha }
            self.rebuildPanels()
            if index >= steps {
                timer.invalidate()
                self.clearAll()
            }
        }
    }

    private func cancelAutoDismiss() {
        autoClearTimer?.invalidate()
        autoClearTimer = nil
        autoFadeTimer?.invalidate()
        autoFadeTimer = nil
        fadeTimer?.invalidate()
        fadeTimer = nil
        stateQueue.sync { globalRenderOpacity = 1 }
    }

    private static func invertedImage(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIColorInvert") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: nil)
        return context.createCGImage(output, from: input.extent)
    }

    private func rebuildPanels() {
        let build = { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            let snapshot = self.stateQueue.sync { () -> (descriptors: [CanvasDescriptor], states: [UUID: CanvasRenderState], invImage: CGImage?, invDisplay: CGDirectDisplayID?, invBounds: CGRect?, invRegion: CGRect?) in
                let descriptors = self.canvases.list()
                var states: [UUID: CanvasRenderState] = [:]
                for descriptor in descriptors {
                    let document = self.canvases.history(for: descriptor.id)?.document ?? AnnotationDocument()
                    let annotations = document.orderedAnnotations
                    let previews = self.transientPreviewOrder.flatMap { key -> [Annotation] in
                        guard self.transientPreviewCanvas[key] == descriptor.id else { return [] }
                        return self.transientPreviews[key] ?? []
                    }
                    var appear: [UUID: Double] = [:]
                    for annotation in annotations {
                        if let start = self.appearStartByID[annotation.id] {
                            let progress = min(1, max(0, (now - start) / 0.22))
                            if progress < 1 { appear[annotation.id] = progress }
                        }
                    }
                    let replay: Double? = descriptor.id == self.inkReplayCanvasID ? self.inkReplayProgress : nil
                    states[descriptor.id] = CanvasRenderState(
                        canvasID: descriptor.id,
                        title: descriptor.title,
                        geometry: descriptor.geometry,
                        annotations: annotations,
                        ink: document.ink,
                        previews: previews,
                        replayProgress: replay,
                        globalOpacity: self.globalRenderOpacity,
                        appearProgressByID: appear
                    )
                }
                return (descriptors, states, self.invertImage, self.invertDisplayID, self.invertBounds, self.invertRegion)
            }

            // 独立画布窗口：按几何/可见性同步句柄，再推送各自渲染状态（互不串画布）。
            _ = self.canvasWindows.reconcile(descriptors: snapshot.descriptors)
            for descriptor in snapshot.descriptors where descriptor.isVisible && descriptor.hasExplicitGeometry {
                if let state = snapshot.states[descriptor.id] {
                    self.canvasWindows.updateState(state)
                }
            }

            // 全屏覆盖层只渲染没有显式几何的可见画布（默认画布保持全屏覆盖层语义）。
            let fullScreenDescriptors = CanvasWindowLayoutPlanner.fullScreenCanvases(for: snapshot.descriptors)
            let fullScreenStates = fullScreenDescriptors.compactMap { snapshot.states[$0.id] }
            let hasFullScreenContent = snapshot.invImage != nil || fullScreenStates.contains { !$0.isEmpty }
            guard hasFullScreenContent else {
                for panel in self.panels { panel.orderOut(nil) }
                self.panels.removeAll()
                return
            }
            let screens = NSScreen.screens
            guard !screens.isEmpty else {
                for panel in self.panels { panel.orderOut(nil) }
                self.panels.removeAll()
                return
            }
            for panel in self.panels {
                panel.update(
                    states: fullScreenStates,
                    invertImage: snapshot.invImage,
                    invertDisplayID: snapshot.invDisplay,
                    invertBounds: snapshot.invBounds,
                    invertRegion: snapshot.invRegion
                )
            }
            // 屏幕数量/排列变化时重建
            if self.panels.count != screens.count || self.panels.contains(where: { panel in !screens.contains(where: { $0.frame == panel.frame }) }) {
                for panel in self.panels { panel.orderOut(nil) }
                self.panels.removeAll()
                for screen in screens {
                    let panel = AnnotationPanel(screen: screen)
                    panel.update(
                        states: fullScreenStates,
                        invertImage: snapshot.invImage,
                        invertDisplayID: snapshot.invDisplay,
                        invertBounds: snapshot.invBounds,
                        invertRegion: snapshot.invRegion
                    )
                    panel.orderFrontRegardless()
                    self.panels.append(panel)
                }
            } else {
                for panel in self.panels where !panel.isVisible {
                    panel.orderFrontRegardless()
                }
            }
        }
        if Thread.isMainThread {
            build()
        } else {
            DispatchQueue.main.sync(execute: build)
        }
    }
}

// MARK: - 协议适配

public extension AnnotationOverlayController {
    @discardableResult
    func annotationAdd(_ annotation: Annotation) -> Annotation {
        addAnnotation(annotation)
    }

    @discardableResult
    func annotationRemove(idString: String) -> Bool {
        removeAnnotation(idString: idString)
    }

    @discardableResult
    func annotationUndo() -> Bool {
        undoAnnotation()
    }

    @discardableResult
    func annotationRedo() -> Bool {
        redoAnnotation()
    }

    func annotationClearAll() {
        clearAll()
    }

    func annotationClearAnnotations(canvasID: String?) {
        _ = clearAnnotations(canvasID: canvasID)
    }

    func annotationCurrentCanvas() -> CanvasDescriptor? {
        currentCanvasDescriptor
    }

    func annotationCanvasErrorMessage() -> String? {
        lastCanvasErrorMessage
    }

    @discardableResult
    func annotationCreateCanvas(title: String?) -> CanvasDescriptor? {
        createCanvas(title: title)
    }

    @discardableResult
    func annotationCreateCanvas(title: String?, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32?) -> CanvasDescriptor? {
        let origin: CGPoint? = {
            guard let originX, let originY, originX.isFinite, originY.isFinite else { return nil }
            return CGPoint(x: originX, y: originY)
        }()
        let size: CGSize? = {
            guard let width, let height, width.isFinite, height.isFinite, width >= 1, height >= 1 else { return nil }
            return CGSize(width: width, height: height)
        }()
        return createCanvas(title: title, origin: origin, size: size, displayID: displayID)
    }

    @discardableResult
    func annotationUpdateCanvas(id: String, originX: Double?, originY: Double?, width: Double?, height: Double?, displayID: UInt32?) -> CanvasDescriptor? {
        updateCanvasGeometry(canvasID: id, originX: originX, originY: originY, width: width, height: height, displayID: displayID)
    }

    @discardableResult
    func annotationSetCanvasVisible(id: String, visible: Bool) -> Bool {
        setCanvasVisible(canvasID: id, visible: visible)
    }

    @discardableResult
    func annotationSwitchCanvas(id: String) -> Bool {
        switchCanvas(id: id)
    }

    @discardableResult
    func annotationDeleteCanvas(id: String) -> Bool {
        deleteCanvas(id: id)
    }

    func annotationListCanvases() -> [CanvasDescriptor] {
        listCanvases()
    }

    @discardableResult
    func annotationApplyInk(tool: String, gesture: String?, points: [CGPoint], color: String?, lineWidth: Double, opacity: Double, canvasID: String?) -> Bool {
        applyInk(tool: tool, gesture: gesture, points: points, color: color, lineWidth: lineWidth, opacity: opacity, canvasID: canvasID)
    }

    func annotationAddInkStroke(_ stroke: InkStroke) {
        addInkStroke(stroke)
    }

    @discardableResult
    func annotationInvert(region: CGRect?) -> Bool {
        invert(region: region)
    }

    @discardableResult
    func annotationAddArrow(from: CGPoint, to: CGPoint, color: String?, lineWidth: Double, opacity: Double) -> Annotation {
        addAnnotation(Annotation(kind: .arrow, points: [from, to], color: color, lineWidth: lineWidth, opacity: opacity))
    }

    @discardableResult
    func annotationAddText(origin: CGPoint, text: String, color: String?, size: Int, background: String?, alignment: String, opacity: Double) -> Annotation {
        addText(origin: origin, text: text, color: color, size: size, background: background, alignment: alignment, opacity: opacity)
    }
}

private final class AnnotationPanel: NSPanel {
    init(screen: NSScreen) {
        let frame = screen.frame
        let displayID: CGDirectDisplayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let cgBounds = CGDisplayBounds(displayID)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = true
        self.level = .screenSaver
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.hidesOnDeactivate = false
        let view = AnnotationCanvasView(frame: CGRect(origin: .zero, size: frame.size), cgBounds: cgBounds, displayID: displayID)
        self.contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(
        states: [CanvasRenderState],
        invertImage: CGImage?,
        invertDisplayID: CGDirectDisplayID?,
        invertBounds: CGRect?,
        invertRegion: CGRect?
    ) {
        guard let view = contentView as? AnnotationCanvasView else { return }
        view.states = states
        view.invertImage = invertImage
        view.invertDisplayID = invertDisplayID
        view.invertBounds = invertBounds
        view.invertRegion = invertRegion
        view.needsDisplay = true
    }
}

private final class AnnotationCanvasView: NSView {
    let cgBounds: CGRect
    let displayID: CGDirectDisplayID
    var states: [CanvasRenderState] = []
    var invertImage: CGImage?
    var invertDisplayID: CGDirectDisplayID?
    var invertBounds: CGRect?
    var invertRegion: CGRect?

    init(frame: NSRect, cgBounds: CGRect, displayID: CGDirectDisplayID) {
        self.cgBounds = cgBounds
        self.displayID = displayID
        super.init(frame: frame)
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let invertImage, let invertBounds, let invDisplay = invertDisplayID,
           invDisplay == displayID {
            _ = invertBounds
            ctx.saveGState()
            if let region = invertRegion {
                let local = CGRect(
                    x: region.minX - cgBounds.minX,
                    y: region.minY - cgBounds.minY,
                    width: region.width,
                    height: region.height
                )
                ctx.clip(to: local)
            }
            ctx.draw(invertImage, in: CGRect(origin: .zero, size: bounds.size))
            ctx.restoreGState()
        }

        let origin = CGPoint(x: cgBounds.minX, y: cgBounds.minY)
        for state in states where !state.isEmpty {
            AnnotationRenderer.render(
                annotations: state.renderedAnnotations,
                in: ctx,
                origin: origin,
                canvasSize: bounds.size,
                displayID: displayID,
                globalOpacity: state.globalOpacity,
                appearProgressByID: state.appearProgressByID
            )
            ctx.saveGState()
            ctx.clip(to: CGRect(origin: .zero, size: bounds.size))
            InkDocument.render(strokes: state.ink.strokes, in: ctx, origin: origin, timelineProgress: state.replayProgress)
            ctx.restoreGState()
        }
    }
}
