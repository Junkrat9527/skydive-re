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
}

/// 桌面批注/反色覆盖层：无边框、鼠标穿透、不抢焦点；使用公开 AppKit/CoreAnimation/CoreImage API。
/// 支持形状/文字/序号/高亮/路径/聚光/暗化/反色、多显示器归属、撤销重做、清空、按 id 删除、层级顺序与可选自动淡出/清除。
public final class AnnotationOverlayController: @unchecked Sendable, AnnotationActionHandling {
    public static let shared = AnnotationOverlayController()

    private var history = AnnotationHistory()
    private var inkReplayProgress: Double?
    private var replayTimer: Timer?
    private var invertImage: CGImage?
    private var invertDisplayID: CGDirectDisplayID?
    private var invertBounds: CGRect?
    private var invertRegion: CGRect?
    private var panels: [AnnotationPanel] = []
    private var globalRenderOpacity: Double = 1
    private var autoClearTimer: Timer?
    private var autoFadeTimer: Timer?
    private var fadeTimer: Timer?
    private let stateQueue = DispatchQueue(label: "io.github.cleanroom.screenpilot.annotation")

    /// 可注入：显示器列表、选中显示器与设置读取（默认走公开 CG 枚举/设置文件）。
    public var displayProvider: () -> [DisplayInfo] = { ScreenCaptureService.onlineDisplays() }
    public var selectedDisplayIDProvider: () -> CGDirectDisplayID? = {
        ScreenCaptureService.resolveDisplay()?.displayID ?? ScreenCaptureService.mainDisplayID()
    }
    public var settingsProvider: () -> ScreenPilotSettings = { SettingsStore().settings }

    private init() {}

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
            _ = history.perform { $0.ink.add(stroke) }
            inkReplayProgress = nil
        }
        scheduleAutoDismissIfNeeded()
        rebuildPanels()
    }

    /// 从 JSON 恢复墨迹文档（用于回放/保存）。
    public func loadInkDocument(_ document: InkDocument) {
        stateQueue.sync {
            _ = history.perform { $0.ink = document }
            inkReplayProgress = nil
        }
        rebuildPanels()
    }

    public var inkDocument: InkDocument {
        stateQueue.sync { history.document.ink }
    }

    public var annotations: [Annotation] {
        stateQueue.sync { history.document.orderedAnnotations }
    }

    public var canUndoAnnotation: Bool { stateQueue.sync { history.canUndo } }
    public var canRedoAnnotation: Bool { stateQueue.sync { history.canRedo } }

    // MARK: - 富批注 API

    @discardableResult
    public func addAnnotation(_ annotation: Annotation) -> Annotation {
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
            _ = history.perform { doc in
                result = doc.append(prepared)
            }
            return result
        }
        scheduleAutoDismissIfNeeded()
        rebuildPanels()
        return stored
    }

    @discardableResult
    public func removeAnnotation(idString: String) -> Bool {
        let removed = stateQueue.sync { history.removeAnnotation(idString: idString) }
        if removed { rebuildPanels() }
        return removed
    }

    @discardableResult
    public func removeAnnotation(id: UUID) -> Bool {
        let removed = stateQueue.sync { history.removeAnnotation(id: id) }
        if removed { rebuildPanels() }
        return removed
    }

    @discardableResult
    public func undoAnnotation() -> Bool {
        let ok = stateQueue.sync { history.undo() }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func redoAnnotation() -> Bool {
        let ok = stateQueue.sync { history.redo() }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func bringAnnotationToFront(id: UUID) -> Bool {
        let ok = stateQueue.sync { history.perform { doc in _ = doc.bringToFront(id: id) } }
        if ok { rebuildPanels() }
        return ok
    }

    @discardableResult
    public func sendAnnotationToBack(id: UUID) -> Bool {
        let ok = stateQueue.sync { history.perform { doc in _ = doc.sendToBack(id: id) } }
        if ok { rebuildPanels() }
        return ok
    }

    public func clearInk() {
        stateQueue.sync {
            _ = history.perform { $0.ink.clear() }
            inkReplayProgress = nil
        }
        rebuildPanels()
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
        let total = max(0.4, stateQueue.sync { history.document.ink.totalDuration })
        stateQueue.sync { inkReplayProgress = 0 }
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
                    self.stateQueue.sync { self.inkReplayProgress = nil }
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
        stateQueue.sync { inkReplayProgress = nil }
        rebuildPanels()
    }

    /// 按步逐步显示（step = 0...strokes.count）；基于当前回放暂定总时长映射到 timelineProgress。
    public func showInkStep(_ step: Int) {
        let (progress, strokes) = stateQueue.sync { () -> (Double, Int) in
            let doc = history.document.ink
            return (doc.replayProgress(atStep: step), doc.strokes.count)
        }
        _ = strokes
        stateQueue.sync { inkReplayProgress = progress }
        rebuildPanels()
        if progress >= 1 {
            DispatchQueue.main.async { [weak self] in
                self?.stateQueue.sync { self?.inkReplayProgress = nil }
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
            _ = history.clearAll()
            inkReplayProgress = nil
            invertImage = nil
            invertDisplayID = nil
            invertBounds = nil
            invertRegion = nil
        }
        rebuildPanels()
    }

    public var annotationCount: Int {
        stateQueue.sync { history.document.annotations.count + history.document.ink.strokes.count }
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
            let annotations = self.stateQueue.sync { self.history.document.orderedAnnotations }
            let invImage = self.stateQueue.sync { self.invertImage }
            let invDisplay = self.stateQueue.sync { self.invertDisplayID }
            let invBounds = self.stateQueue.sync { self.invertBounds }
            let invRegion = self.stateQueue.sync { self.invertRegion }
            let inkDoc = self.stateQueue.sync { self.history.document.ink }
            let replayProgress = self.stateQueue.sync { self.inkReplayProgress }
            let opacity = self.stateQueue.sync { self.globalRenderOpacity }
            let hasContent = !annotations.isEmpty || !inkDoc.isEmpty || invImage != nil
            if !hasContent {
                for panel in self.panels { panel.orderOut(nil) }
                self.panels.removeAll()
                return
            }
            let screens = NSScreen.screens
            for panel in self.panels {
                panel.update(annotations: annotations, ink: inkDoc, replayProgress: replayProgress, invertImage: invImage, invertDisplayID: invDisplay, invertBounds: invBounds, invertRegion: invRegion, globalOpacity: opacity)
            }
            // 屏幕数量/排列变化时重建
            if self.panels.count != screens.count || self.panels.contains(where: { panel in !screens.contains(where: { $0.frame == panel.frame }) }) {
                for panel in self.panels { panel.orderOut(nil) }
                self.panels.removeAll()
                for screen in screens {
                    let panel = AnnotationPanel(screen: screen)
                    panel.update(annotations: annotations, ink: inkDoc, replayProgress: replayProgress, invertImage: invImage, invertDisplayID: invDisplay, invertBounds: invBounds, invertRegion: invRegion, globalOpacity: opacity)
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
        annotations: [Annotation],
        ink: InkDocument,
        replayProgress: Double?,
        invertImage: CGImage?,
        invertDisplayID: CGDirectDisplayID?,
        invertBounds: CGRect?,
        invertRegion: CGRect?,
        globalOpacity: Double
    ) {
        guard let view = contentView as? AnnotationCanvasView else { return }
        view.annotations = annotations
        view.ink = ink
        view.replayProgress = replayProgress
        view.invertImage = invertImage
        view.invertDisplayID = invertDisplayID
        view.invertBounds = invertBounds
        view.invertRegion = invertRegion
        view.globalOpacity = globalOpacity
        view.needsDisplay = true
    }
}

private final class AnnotationCanvasView: NSView {
    let cgBounds: CGRect
    let displayID: CGDirectDisplayID
    var annotations: [Annotation] = []
    var ink = InkDocument()
    var replayProgress: Double?
    var invertImage: CGImage?
    var invertDisplayID: CGDirectDisplayID?
    var invertBounds: CGRect?
    var invertRegion: CGRect?
    var globalOpacity: Double = 1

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

        AnnotationRenderer.render(
            annotations: annotations,
            in: ctx,
            origin: CGPoint(x: cgBounds.minX, y: cgBounds.minY),
            canvasSize: bounds.size,
            displayID: displayID,
            globalOpacity: globalOpacity
        )

        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: bounds.size))
        InkDocument.render(strokes: ink.strokes, in: ctx, origin: CGPoint(x: cgBounds.minX, y: cgBounds.minY), timelineProgress: replayProgress)
        ctx.restoreGState()
    }
}
