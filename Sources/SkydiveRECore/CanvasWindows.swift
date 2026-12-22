import Foundation
import AppKit
import CoreGraphics

/// 独立画布窗口的坐标换算（AppKit 左下原点 ↔ CoreGraphics 左上原点）与纯布局规划。
public enum CanvasWindowCoordinateSpace {
    /// 主显示器高度（AppKit 主屏 frame 高度与 CG 主屏 bounds 高度一致）。
    public static func primaryScreenHeight() -> CGFloat {
        let height = CGDisplayBounds(CGMainDisplayID()).height
        return height > 0 ? height : (NSScreen.screens.first?.frame.height ?? 0)
    }

    /// 全局 CG 矩形（左上原点，y 向下）→ AppKit 全局矩形（左下原点，y 向上）。
    public static func appKitRect(fromCGRect rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenHeight - rect.minY - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    /// AppKit 全局矩形 → 全局 CG 矩形（左上原点，y 向下）。
    public static func cgRect(fromAppKitRect rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenHeight - rect.minY - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    public static func appKitRect(for geometry: CanvasGeometry, primaryScreenHeight: CGFloat = primaryScreenHeight()) -> CGRect {
        appKitRect(fromCGRect: geometry.cgRect, primaryScreenHeight: primaryScreenHeight)
    }

    public static func geometry(fromAppKitRect rect: CGRect, primaryScreenHeight: CGFloat = primaryScreenHeight(), displayID: UInt32? = nil) -> CanvasGeometry? {
        let cg = cgRect(fromAppKitRect: rect, primaryScreenHeight: primaryScreenHeight)
        return CanvasGeometry(cgRect: cg, displayID: displayID)
    }

    /// 多屏/负坐标安全校验：有限值、正尺寸、落在至少一块屏幕附近（允许部分越界，但拒绝完全不可见）。
    public static func isPlausibleGeometry(_ geometry: CanvasGeometry, screens: [CGRect] = NSScreen.screens.map(\.frame)) -> Bool {
        guard geometry.isValid else { return false }
        let appKit = appKitRect(for: geometry)
        if screens.isEmpty { return true }
        return screens.contains { $0.intersects(appKit) || appKit.contains(CGPoint(x: $0.midX, y: $0.midY)) }
    }
}

/// 独立窗口规格（只描述需要真实窗口的画布：显式 geometry 且可见）。
public struct CanvasWindowSpec: Equatable, Sendable {
    public var canvasID: UUID
    public var title: String
    public var geometry: CanvasGeometry
    public var displayID: UInt32?

    public init(canvasID: UUID, title: String, geometry: CanvasGeometry, displayID: UInt32? = nil) {
        self.canvasID = canvasID
        self.title = title
        self.geometry = geometry
        self.displayID = displayID ?? geometry.displayID
    }
}

/// 纯布局规划：哪些画布走独立窗口、哪些走全屏覆盖层。
public enum CanvasWindowLayoutPlanner {
    public static func windowSpecs(for descriptors: [CanvasDescriptor]) -> [CanvasWindowSpec] {
        descriptors.compactMap { descriptor in
            guard descriptor.isVisible, let geometry = descriptor.geometry else { return nil }
            return CanvasWindowSpec(canvasID: descriptor.id, title: descriptor.title, geometry: geometry, displayID: descriptor.displayID)
        }
    }

    public static func fullScreenCanvases(for descriptors: [CanvasDescriptor]) -> [CanvasDescriptor] {
        descriptors.filter { $0.isVisible && !$0.hasExplicitGeometry }
    }
}

/// 单个画布的渲染快照（屏幕覆盖层与独立窗口共用；预览与动画进度按画布隔离，互不串画布）。
public struct CanvasRenderState: Equatable, Sendable {
    public var canvasID: UUID
    public var title: String
    public var geometry: CanvasGeometry?
    public var annotations: [Annotation]
    public var ink: InkDocument
    public var previews: [Annotation]
    public var replayProgress: Double?
    public var globalOpacity: Double
    /// 新批注出现动画进度（0...1，缺省视为 1 直接完成）。
    public var appearProgressByID: [UUID: Double]

    public init(
        canvasID: UUID,
        title: String = "",
        geometry: CanvasGeometry? = nil,
        annotations: [Annotation] = [],
        ink: InkDocument = InkDocument(),
        previews: [Annotation] = [],
        replayProgress: Double? = nil,
        globalOpacity: Double = 1,
        appearProgressByID: [UUID: Double] = [:]
    ) {
        self.canvasID = canvasID
        self.title = title
        self.geometry = geometry
        self.annotations = annotations
        self.ink = ink
        self.previews = previews
        self.replayProgress = replayProgress
        self.globalOpacity = globalOpacity
        self.appearProgressByID = appearProgressByID
    }

    public var renderedAnnotations: [Annotation] { annotations + previews }
    public var isEmpty: Bool { annotations.isEmpty && previews.isEmpty && ink.isEmpty }
}

public struct CanvasWindowCallbacks {
    public var onClose: (UUID) -> Void
    public var onGeometryChange: (UUID, CanvasGeometry) -> Void

    public init(onClose: @escaping (UUID) -> Void, onGeometryChange: @escaping (UUID, CanvasGeometry) -> Void) {
        self.onClose = onClose
        self.onGeometryChange = onGeometryChange
    }
}

/// 可注入的窗口句柄：真实 AppKit 面板或离线测试 fake。
public protocol CanvasWindowHandle: AnyObject {
    var canvasID: UUID { get }
    var currentGeometry: CanvasGeometry { get }
    var isVisible: Bool { get }
    func updateGeometry(_ geometry: CanvasGeometry)
    func updateState(_ state: CanvasRenderState)
    func setVisible(_ visible: Bool)
    func close()
}

public protocol CanvasWindowFactory: AnyObject {
    func makeWindow(for spec: CanvasWindowSpec, callbacks: CanvasWindowCallbacks) -> CanvasWindowHandle
}

/// 独立画布窗口管理器：按 CanvasDescriptor 创建/更新/关闭窗口句柄；纯逻辑可注入 fake factory 测试。
public final class CanvasWindowManager {
    public let factory: CanvasWindowFactory
    public private(set) var handles: [UUID: CanvasWindowHandle] = [:]
    public private(set) var lastStates: [UUID: CanvasRenderState] = [:]
    /// 窗口 HUD 关闭按钮回调（覆盖层设置：隐藏该画布）。
    public var onRequestClose: ((UUID) -> Void)?
    /// 窗口 HUD 拖拽/缩放结束时的几何回写回调（覆盖层设置：更新 CanvasDescriptor 几何）。
    public var onGeometryChange: ((UUID, CanvasGeometry) -> Void)?

    public init(factory: CanvasWindowFactory = AppKitCanvasWindowFactory()) {
        self.factory = factory
    }

    public var activeCanvasIDs: Set<UUID> { Set(handles.keys) }
    public var windowCount: Int { handles.count }

    private func makeCallbacks() -> CanvasWindowCallbacks {
        CanvasWindowCallbacks(
            onClose: { [weak self] id in
                self?.onRequestClose?(id)
            },
            onGeometryChange: { [weak self] id, geometry in
                self?.onGeometryChange?(id, geometry)
            }
        )
    }

    /// 按当前画布列表对齐窗口：显式几何且可见的画布建独立窗口，隐藏/删除/清除几何的关闭窗口。
    @discardableResult
    public func reconcile(descriptors: [CanvasDescriptor]) -> [CanvasWindowSpec] {
        let specs = CanvasWindowLayoutPlanner.windowSpecs(for: descriptors)
        let desired = Set(specs.map(\.canvasID))
        for id in Array(handles.keys) where !desired.contains(id) {
            handles[id]?.close()
            handles.removeValue(forKey: id)
            lastStates.removeValue(forKey: id)
        }
        for spec in specs {
            if let handle = handles[spec.canvasID] {
                if handle.currentGeometry != spec.geometry { handle.updateGeometry(spec.geometry) }
                handle.setVisible(true)
            } else {
                let handle = factory.makeWindow(for: spec, callbacks: makeCallbacks())
                handles[spec.canvasID] = handle
                handle.updateGeometry(spec.geometry)
                handle.setVisible(true)
            }
        }
        return specs
    }

    public func updateState(_ state: CanvasRenderState) {
        guard let handle = handles[state.canvasID] else { return }
        lastStates[state.canvasID] = state
        if let geometry = state.geometry, handle.currentGeometry != geometry {
            handle.updateGeometry(geometry)
        }
        handle.updateState(state)
    }

    public func close(canvasID: UUID) {
        handles[canvasID]?.close()
        handles.removeValue(forKey: canvasID)
        lastStates.removeValue(forKey: canvasID)
    }

    public func closeAll() {
        for handle in handles.values { handle.close() }
        handles.removeAll()
        lastStates.removeAll()
    }
}

public extension Notification.Name {
    /// 独立画布窗口 HUD 关闭按钮请求隐藏该画布（userInfo/object 为 canvasID）。
    static let canvasWindowRequestedClose = Notification.Name("io.github.cleanroom.skydive-re.canvas-window.close")
    /// 独立画布窗口 HUD 拖拽/缩放回写几何（userInfo: canvasID, geometry）。
    static let canvasWindowGeometryChanged = Notification.Name("io.github.cleanroom.skydive-re.canvas-window.geometry")
}

// MARK: - AppKit 窗口宿主（真实 GUI 路径；离线自测使用 fake factory，不触发）

public final class AppKitCanvasWindowFactory: CanvasWindowFactory {
    public init() {}

    public func makeWindow(for spec: CanvasWindowSpec, callbacks: CanvasWindowCallbacks) -> CanvasWindowHandle {
        AppKitCanvasWindowHandle(spec: spec, callbacks: callbacks)
    }
}

/// 独立画布窗口句柄：
/// - 内容面板：透明无边框、`ignoresMouseEvents = true`，正文区域不拦截底层点击（所有鼠标穿透）；
/// - 顶部 HUD 面板：仅一条可交互标题条（拖拽移动 / 右侧缩放握把 / 关闭按钮），不抢焦点、跨 Space。
/// 交互边界：只有 HUD 条会接收鼠标事件；画布正文区域始终穿透。
final class AppKitCanvasWindowHandle: CanvasWindowHandle {
    let canvasID: UUID
    private let callbacks: CanvasWindowCallbacks
    private var geometry: CanvasGeometry
    private var title: String
    private let contentPanel: NSPanel
    private let hudPanel: NSPanel
    private let canvasView: CanvasWindowContentView
    private let hudView: CanvasHUDView
    private var visible = false
    private var state: CanvasRenderState?

    var currentGeometry: CanvasGeometry { geometry }
    var isVisible: Bool { visible }

    init(spec: CanvasWindowSpec, callbacks: CanvasWindowCallbacks) {
        self.canvasID = spec.canvasID
        self.callbacks = callbacks
        self.geometry = spec.geometry
        self.title = spec.title
        let appFrame = CanvasWindowCoordinateSpace.appKitRect(for: spec.geometry)
        let contentPanel = NSPanel(
            contentRect: appFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        contentPanel.isOpaque = false
        contentPanel.backgroundColor = .clear
        contentPanel.hasShadow = false
        contentPanel.ignoresMouseEvents = true
        contentPanel.level = .floating
        contentPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentPanel.hidesOnDeactivate = false
        contentPanel.isMovable = false
        contentPanel.isReleasedWhenClosed = false
        let view = CanvasWindowContentView(frame: CGRect(origin: .zero, size: appFrame.size))
        contentPanel.contentView = view
        self.contentPanel = contentPanel
        self.canvasView = view

        let hudFrame = AppKitCanvasWindowHandle.hudFrame(forCanvasFrame: appFrame)
        let hudPanel = NSPanel(
            contentRect: hudFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = true
        hudPanel.ignoresMouseEvents = false
        hudPanel.level = .floating
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hudPanel.hidesOnDeactivate = false
        hudPanel.isMovable = false
        hudPanel.isReleasedWhenClosed = false
        let hud = CanvasHUDView(frame: CGRect(origin: .zero, size: hudFrame.size))
        hud.title = spec.title
        hudPanel.contentView = hud
        self.hudPanel = hudPanel
        self.hudView = hud

        hud.onClose = { [weak self] in
            guard let self else { return }
            self.callbacks.onClose(self.canvasID)
        }
        hud.onDrag = { [weak self] delta in
            guard let self else { return }
            var frame = self.contentPanel.frame
            frame.origin.x += delta.x
            frame.origin.y += delta.y
            self.applyContentFrameFromHUD(frame)
        }
        hud.onResize = { [weak self] delta in
            guard let self else { return }
            var frame = self.contentPanel.frame
            let minWidth: CGFloat = 120
            let minHeight: CGFloat = 90
            let newWidth = max(minWidth, frame.width + delta.x)
            let newHeight = max(minHeight, frame.height - delta.y)
            frame.origin.y -= (newHeight - frame.height)
            frame.size = CGSize(width: newWidth, height: newHeight)
            self.applyContentFrameFromHUD(frame)
        }
        hud.onEditingEnded = { [weak self] in
            guard let self else { return }
            self.callbacks.onGeometryChange(self.canvasID, self.geometry)
        }
    }

    private static func hudFrame(forCanvasFrame frame: CGRect) -> CGRect {
        let hudHeight: CGFloat = min(30, max(20, min(frame.height, 30)))
        return CGRect(x: frame.minX, y: frame.maxY - hudHeight, width: max(120, frame.width), height: hudHeight)
    }

    private func applyContentFrameFromHUD(_ frame: CGRect) {
        let clamped = CGRect(x: frame.minX, y: frame.minY, width: max(120, frame.width), height: max(90, frame.height))
        contentPanel.setFrame(clamped, display: true)
        let appKitHUD = AppKitCanvasWindowHandle.hudFrame(forCanvasFrame: clamped)
        hudPanel.setFrame(appKitHUD, display: true)
        if let newGeometry = CanvasWindowCoordinateSpace.geometry(fromAppKitRect: clamped, displayID: geometry.displayID), newGeometry != geometry {
            geometry = newGeometry
            canvasView.geometry = newGeometry
            canvasView.needsDisplay = true
        }
    }

    func updateGeometry(_ geometry: CanvasGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        let appFrame = CanvasWindowCoordinateSpace.appKitRect(for: geometry)
        contentPanel.setFrame(appFrame, display: true)
        hudPanel.setFrame(AppKitCanvasWindowHandle.hudFrame(forCanvasFrame: appFrame), display: true)
        canvasView.geometry = geometry
        canvasView.needsDisplay = true
    }

    func updateState(_ state: CanvasRenderState) {
        self.state = state
        if !state.title.isEmpty, state.title != title {
            title = state.title
            hudView.title = state.title
            hudView.needsDisplay = true
        }
        canvasView.state = state
        canvasView.needsDisplay = true
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if visible {
            contentPanel.orderFrontRegardless()
            hudPanel.orderFrontRegardless()
        } else {
            contentPanel.orderOut(nil)
            hudPanel.orderOut(nil)
        }
    }

    func close() {
        visible = false
        contentPanel.orderOut(nil)
        hudPanel.orderOut(nil)
    }
}

private final class CanvasWindowContentView: NSView {
    var state: CanvasRenderState?
    var geometry: CanvasGeometry?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard let state, let origin = state.geometry?.cgRect ?? geometry?.cgRect else { return }
        let boundsRect = CGRect(origin: .zero, size: bounds.size)
        ctx.saveGState()
        ctx.clip(to: boundsRect)
        AnnotationRenderer.render(
            annotations: state.annotations + state.previews,
            in: ctx,
            origin: CGPoint(x: origin.minX, y: origin.minY),
            canvasSize: bounds.size,
            displayID: nil,
            globalOpacity: state.globalOpacity,
            appearProgressByID: state.appearProgressByID
        )
        InkDocument.render(
            strokes: state.ink.strokes,
            in: ctx,
            origin: CGPoint(x: origin.minX, y: origin.minY),
            timelineProgress: state.replayProgress
        )
        ctx.restoreGState()
    }
}

private final class CanvasHUDView: NSView {
    var title: String = ""
    var onClose: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onResize: ((CGPoint) -> Void)?
    var onEditingEnded: (() -> Void)?
    private var lastMouse: NSPoint?
    private var mode: Mode = .none

    private enum Mode { case none, drag, resize }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private var closeRect: CGRect { CGRect(x: bounds.width - 26, y: 0, width: 26, height: bounds.height) }
    private var resizeRect: CGRect { CGRect(x: bounds.width - 52, y: 0, width: 26, height: bounds.height) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: min(10, rect.height / 2), cornerHeight: min(10, rect.height / 2), transform: nil)
        // 自绘深色半透明磨砂条（clean-room，纯 CoreGraphics；不使用官方素材）。
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 0.78).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92)
        ]
        let label = NSAttributedString(string: String(title.prefix(48)), attributes: attributes)
        let previous = NSGraphicsContext.current
        let nc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nc
        label.draw(at: CGPoint(x: 10, y: max(2, (bounds.height - label.size().height) / 2)))
        // 关闭按钮 ×
        let close = NSAttributedString(string: "×", attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.78)
        ])
        close.draw(at: CGPoint(x: closeRect.midX - close.size().width / 2, y: max(1, (bounds.height - close.size().height) / 2)))
        // 缩放握把：两条斜线
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.2)
        let rx = resizeRect.midX + 3
        let ry = bounds.midY + 3
        for offset in [CGFloat(0), 4] {
            ctx.move(to: CGPoint(x: rx - 8 + offset, y: ry - 1))
            ctx.addLine(to: CGPoint(x: rx - 1, y: ry - 8 + offset))
            ctx.strokePath()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.current = previous
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        lastMouse = NSEvent.mouseLocation
        if closeRect.contains(local) {
            mode = .none
            onClose?()
            return
        }
        mode = resizeRect.contains(local) ? .resize : .drag
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode != .none, let last = lastMouse else { return }
        let current = NSEvent.mouseLocation
        let delta = CGPoint(x: current.x - last.x, y: current.y - last.y)
        lastMouse = current
        if mode == .drag { onDrag?(delta) } else { onResize?(delta) }
    }

    override func mouseUp(with event: NSEvent) {
        if mode != .none { onEditingEnded?() }
        mode = .none
        lastMouse = nil
    }
}
