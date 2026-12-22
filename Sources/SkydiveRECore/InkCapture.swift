import Foundation
import AppKit
import CoreGraphics

/// 交互式桌面手绘状态模型（纯逻辑，便于离线测试）：在桌面覆盖层上按住拖动产生 Ink 笔触。
public struct InkCaptureState: Equatable, Sendable {
    public var tool: InkTool
    public var color: String
    public var width: Double
    public var draftPoints: [InkPoint]

    public init(tool: InkTool = .pen, color: String? = nil, width: Double? = nil) {
        self.tool = tool
        let defaults = Self.defaults(for: tool)
        self.color = color ?? defaults.color
        self.width = max(0.5, min(64, width ?? defaults.width))
        self.draftPoints = []
    }

    public static func defaults(for tool: InkTool) -> (color: String, width: Double) {
        switch tool {
        case .pen: return ("cyan", 4)
        case .highlighter: return ("yellow", 18)
        case .eraser: return ("white", 16)
        }
    }

    public var isDrawing: Bool { !draftPoints.isEmpty }

    public var draftStroke: InkStroke? {
        guard !draftPoints.isEmpty else { return nil }
        return InkStroke(tool: tool, color: color, width: width, points: draftPoints, createdAt: draftPoints.first?.time ?? 0)
    }

    public mutating func selectTool(_ newTool: InkTool) {
        if newTool != tool || draftPoints.isEmpty {
            let defaults = Self.defaults(for: newTool)
            tool = newTool
            color = defaults.color
            width = defaults.width
        }
    }

    public mutating func cycleTool() {
        switch tool {
        case .pen: selectTool(.highlighter)
        case .highlighter: selectTool(.eraser)
        case .eraser: selectTool(.pen)
        }
    }

    public mutating func begin(at point: CGPoint, time: Double, pressure: Double = 0.5) {
        draftPoints = [InkPoint(x: Double(point.x), y: Double(point.y), pressure: pressure, time: max(0, time))]
    }

    public mutating func move(to point: CGPoint, time: Double, pressure: Double = 0.5) {
        guard !draftPoints.isEmpty else { return }
        let last = draftPoints.last
        if let last, abs(last.x - Double(point.x)) < 0.5, abs(last.y - Double(point.y)) < 0.5 { return }
        draftPoints.append(InkPoint(x: Double(point.x), y: Double(point.y), pressure: pressure, time: max(0, time)))
    }

    @discardableResult
    public mutating func end(time: Double) -> InkStroke? {
        defer { draftPoints = [] }
        guard let first = draftPoints.first else { return nil }
        var stroke = InkStroke(tool: tool, color: color, width: width, points: draftPoints, createdAt: first.time)
        if let last = draftPoints.last, last.time < first.time {
            stroke.createdAt = max(0, time - max(0, first.time))
        }
        return stroke
    }

    public mutating func cancel() {
        draftPoints = []
    }
}

public enum InkCaptureKeyCommand: Equatable, Sendable {
    case stop
    case undo
    case redo
    case selectPen
    case selectHighlighter
    case selectEraser
    case passThrough
}

/// 可离线测试的手绘快捷键路由（不依赖真实键盘事件/权限）。
public enum InkCaptureKeyRouter {
    public static func command(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String?
    ) -> InkCaptureKeyCommand {
        switch keyCode {
        case 53: return .stop
        case 51, 117: return .undo
        default: break
        }
        let character = charactersIgnoringModifiers?.lowercased()
        let commandDown = modifiers.contains(.command)
        let shiftDown = modifiers.contains(.shift)
        if commandDown, character == "z" || keyCode == 6 {
            return shiftDown ? .redo : .undo
        }
        if !commandDown, !modifiers.contains(.control), !modifiers.contains(.option) {
            switch character {
            case "1": return .selectPen
            case "2": return .selectHighlighter
            case "3": return .selectEraser
            default: break
            }
        }
        return .passThrough
    }
}

/// 交互式桌面手绘入口（不占用 Ctrl+Shift，不改变系统权限）：
/// 从菜单栏「桌面手绘」进入，覆盖层鼠标穿透关闭、接收拖动并写入 AnnotationOverlayController 的 Ink 文档；
/// 结束后笔迹仍保留在桌面覆盖层，可撤销/重做/清空/保存到 InkLibrary。
public final class InkCaptureController: @unchecked Sendable {
    public static let shared = InkCaptureController()

    public private(set) var isCapturing = false
    public private(set) var state = InkCaptureState()
    public var onStateChange: ((Bool, InkTool) -> Void)?

    private var panels: [InkCapturePanel] = []
    private var hud: InkCaptureHUD?
    private var eventMonitor: Any?
    private let overlay: AnnotationOverlayController

    private init(overlay: AnnotationOverlayController = .shared) {
        self.overlay = overlay
    }

    public func toggle() {
        if Thread.isMainThread {
            isCapturing ? _ = stop() : start()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isCapturing ? _ = self.stop() : self.start()
            }
        }
    }

    public func start() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.start() }
            return
        }
        guard !isCapturing else { return }
        guard let app = NSApp else { return }
        isCapturing = true
        state = InkCaptureState(tool: state.tool)
        buildPanels()
        installKeyMonitor()
        refreshPanels()
        app.activate(ignoringOtherApps: true)
        onStateChange?(true, state.tool)
    }

    @discardableResult
    public func stop() -> InkSession? {
        if !Thread.isMainThread {
            var result: InkSession?
            DispatchQueue.main.sync { result = self.stop() }
            return result
        }
        guard isCapturing else { return nil }
        isCapturing = false
        state.cancel()
        teardownPanels()
        removeKeyMonitor()
        let document = overlay.inkDocument
        let session: InkSession?
        if !document.isEmpty {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            session = overlay.saveInkSession(name: "桌面手绘 \(formatter.string(from: Date()))")
        } else {
            session = nil
        }
        onStateChange?(false, state.tool)
        return session
    }

    public func selectTool(_ tool: InkTool) {
        state.selectTool(tool)
        if isCapturing { refreshPanels() }
    }

    public func undo() {
        _ = overlay.undoAnnotation()
        if isCapturing { refreshPanels() }
    }

    public func redo() {
        _ = overlay.redoAnnotation()
        if isCapturing { refreshPanels() }
    }

    /// 手绘 HUD 文案（含撤销/重做快捷键提示），供界面与离线自测共用。
    public static func hudText(for tool: InkTool) -> String {
        let toolName: String
        switch tool {
        case .pen: toolName = "钢笔"
        case .highlighter: toolName = "荧光笔"
        case .eraser: toolName = "橡皮"
        }
        return "桌面手绘（\(toolName)）：拖动绘制 · 1 钢笔 / 2 荧光笔 / 3 橡皮 · ⌘Z 撤销 · ⌘⇧Z 重做 · 右键或 Esc 完成"
    }

    public func clear() {
        overlay.clearInk()
        if isCapturing { refreshPanels() }
    }

    // MARK: - 覆盖层窗口

    private func buildPanels() {
        teardownPanels()
        for screen in NSScreen.screens {
            let panel = InkCapturePanel(screen: screen)
            guard let view = panel.contentView as? InkCaptureCanvasView else { continue }
            view.onBegan = { [weak self] point, pressure, time in
                guard let self else { return }
                self.state.begin(at: point, time: time, pressure: pressure)
                self.refreshPanels()
            }
            view.onMoved = { [weak self] point, pressure, time in
                guard let self else { return }
                self.state.move(to: point, time: time, pressure: pressure)
                self.refreshPanels()
            }
            view.onEnded = { [weak self] time in
                guard let self else { return }
                if let stroke = self.state.end(time: time) {
                    self.overlay.addInkStroke(stroke)
                }
                self.refreshPanels()
            }
            view.onRightClick = { [weak self] in
                guard let self else { return }
                _ = self.stop()
            }
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let hud = InkCaptureHUD(screen: screen)
            hud.orderFrontRegardless()
            self.hud = hud
        }
    }

    private func teardownPanels() {
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
        hud?.orderOut(nil)
        hud = nil
    }

    private func refreshPanels() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refreshPanels() }
            return
        }
        let document = overlay.inkDocument
        let draft = state.draftStroke
        for panel in panels {
            (panel.contentView as? InkCaptureCanvasView)?.update(document: document, draft: draft)
        }
        hud?.update(tool: state.tool)
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isCapturing else { return event }
            let command = InkCaptureKeyRouter.command(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            )
            switch command {
            case .stop:
                _ = self.stop()
                return nil
            case .undo:
                self.undo()
                return nil
            case .redo:
                self.redo()
                return nil
            case .selectPen:
                self.selectTool(.pen)
                return nil
            case .selectHighlighter:
                self.selectTool(.highlighter)
                return nil
            case .selectEraser:
                self.selectTool(.eraser)
                return nil
            case .passThrough:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }
}

private final class InkCapturePanel: NSPanel {
    init(screen: NSScreen) {
        let frame = screen.frame
        let displayID: CGDirectDisplayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let cgBounds = CGDisplayBounds(displayID)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        let view = InkCaptureCanvasView(frame: CGRect(origin: .zero, size: frame.size), cgBounds: cgBounds)
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { true }
}

private final class InkCaptureCanvasView: NSView {
    let cgBounds: CGRect
    var document = InkDocument()
    var draft: InkStroke?
    var onBegan: ((CGPoint, Double, Double) -> Void)?
    var onMoved: ((CGPoint, Double, Double) -> Void)?
    var onEnded: ((Double) -> Void)?
    var onRightClick: (() -> Void)?

    init(frame: NSRect, cgBounds: CGRect) {
        self.cgBounds = cgBounds
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(document: InkDocument, draft: InkStroke?) {
        self.document = document
        self.draft = draft
        needsDisplay = true
    }

    private func globalPoint(for event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: cgBounds.minX + local.x, y: cgBounds.minY + local.y)
    }

    private func pressure(for event: NSEvent) -> Double {
        let value = Double(event.pressure)
        return value > 0.01 ? max(0, min(1, value)) : 0.5
    }

    override func mouseDown(with event: NSEvent) {
        onBegan?(globalPoint(for: event), pressure(for: event), ProcessInfo.processInfo.systemUptime)
    }

    override func mouseDragged(with event: NSEvent) {
        onMoved?(globalPoint(for: event), pressure(for: event), ProcessInfo.processInfo.systemUptime)
    }

    override func mouseUp(with event: NSEvent) {
        onEnded?(ProcessInfo.processInfo.systemUptime)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: bounds.size))
        var strokes = document.strokes
        if let draft { strokes.append(draft) }
        InkDocument.render(strokes: strokes, in: ctx, origin: CGPoint(x: cgBounds.minX, y: cgBounds.minY), timelineProgress: nil)
        ctx.restoreGState()
    }
}

private final class InkCaptureHUD: NSPanel {
    private let label = NSTextField(labelWithString: "")

    init(screen: NSScreen) {
        let width: CGFloat = 620
        let height: CGFloat = 34
        let frame = CGRect(
            x: screen.frame.midX - width / 2,
            y: screen.frame.maxY - height - 18,
            width: width,
            height: height
        )
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        let container = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.82).cgColor
        container.layer?.cornerRadius = height / 2
        label.frame = CGRect(x: 16, y: 6, width: width - 32, height: 22)
        label.alignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        container.addSubview(label)
        contentView = container
        update(tool: .pen)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(tool: InkTool) {
        label.stringValue = InkCaptureController.hudText(for: tool)
    }
}
