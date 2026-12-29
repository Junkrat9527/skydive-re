import Foundation
import AppKit
import AVFoundation
import SkydiveRECore
import QuartzCore

/// 把模型流事件转换成 OverlayUI 的审计/状态更新；独立成可测试 bridge，避免首轮事件被 early return 吞掉。
struct ModelRequestEventUIUpdate: Equatable {
    let rawStatus: String?
    let hint: String?
    let auditMessage: String?
    let nextModel: String?
}

enum ModelRequestEventUIBridge {
    static func apply(_ event: ModelRequestEvent, model: String, step: Int) -> ModelRequestEventUIUpdate {
        var auditMessage: String?
        var nextModel: String?
        var effectiveModel = model
        switch event {
        case .attemptStarted(let attempt, let maxAttempts):
            if attempt > 1 {
                auditMessage = "第\(step)轮模型流式请求：第 \(attempt)/\(maxAttempts) 次尝试"
            }
        case .retrying(let attempt, let maxAttempts, let reason, let delayMs):
            auditMessage = "第\(step)轮模型请求失败（第 \(attempt)/\(maxAttempts) 次）：\(reason)；\(delayMs)ms 后重试"
        case .fallbackStarted(let fromModel, let toModel):
            nextModel = toModel
            effectiveModel = toModel
            auditMessage = "第\(step)轮主模型 \(fromModel) 多次未返回有效正文，自动切换兜底模型 \(toModel)"
        case .streamConnected, .reasoningProgress, .contentStarted:
            break
        }
        return ModelRequestEventUIUpdate(
            rawStatus: ModelRequestStatusPresentation.rawStatus(for: event),
            hint: ModelRequestStatusPresentation.hint(for: event, model: effectiveModel, step: step),
            auditMessage: auditMessage,
            nextModel: nextModel
        )
    }
}

/// 速度档位胶囊（自绘 gauge + 名称），点击固定为无上限（不再降级为有限轮数）。
final class SpeedPillControl: NSControl {
    private let gauge = SpeedGaugeView()
    private let label = NSTextField(labelWithString: "")
    var speed: ModelSpeed = .unlimited {
        didSet {
            gauge.level = speed.gaugeLevel
            label.stringValue = speed.displayName
            toolTip = speed.composerHint
            setAccessibilityLabel(speed.composerHint)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.14).cgColor

        gauge.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(gauge)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            gauge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            gauge.centerYAnchor.constraint(equalTo: centerYAnchor),
            gauge.widthAnchor.constraint(equalToConstant: 24),
            gauge.heightAnchor.constraint(equalToConstant: 13),
            label.leadingAnchor.constraint(equalTo: gauge.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
}

/// 多行 Composer 输入视图：支持占位、拖放文本/文件路径（校验在 ComposerDropValidator）。
final class ComposerTextView: NSTextView {
    var dropHandler: ((NSPasteboard) -> Bool)?
    var onFirstResponderChange: ((Bool) -> Void)?
    var onMouseDown: (() -> Void)?
    /// NSTextView 不持有文本存储/布局管理器/容器的强引用；不在这里保住，初始化返回后整条文本系统会被释放，
    /// 表现为 textStorage/layoutManager/textContainer 全 nil、能聚焦但打不了字。
    private var retainedTextStorage: NSTextStorage?
    private var retainedLayoutManager: NSLayoutManager?
    private var retainedTextContainer: NSTextContainer?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        let effectiveContainer: NSTextContainer
        if let container {
            effectiveContainer = container
            retainedTextContainer = container
        } else {
            let storage = NSTextStorage()
            let layoutManager = NSLayoutManager()
            storage.addLayoutManager(layoutManager)
            let created = NSTextContainer(
                size: NSSize(width: max(1, frameRect.width), height: .greatestFiniteMagnitude)
            )
            created.widthTracksTextView = true
            layoutManager.addTextContainer(created)
            effectiveContainer = created
            retainedTextStorage = storage
            retainedLayoutManager = layoutManager
            retainedTextContainer = created
        }
        super.init(frame: frameRect, textContainer: effectiveContainer)
        registerForDraggedTypes([.string, .fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.string, .fileURL])
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFirstResponderChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFirstResponderChange?(false) }
        return ok
    }

    /// 面板未激活时的第一次点击也直接交给输入框，避免只能激活窗口却无法落光标。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        if let window {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            if !window.isKeyWindow {
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
            }
            window.makeFirstResponder(self)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, window.isVisible else { return }
                if !NSApp.isActive {
                    NSApp.activate(ignoringOtherApps: true)
                }
                if !window.isKeyWindow {
                    window.makeKey()
                }
                if window.isKeyWindow, window.firstResponder !== self {
                    window.makeFirstResponder(self)
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let dropHandler, dropHandler(sender.draggingPasteboard) {
            return true
        }
        return super.performDragOperation(sender)
    }
}

/// 输入卡占位文案：不拦截鼠标，让点击落到输入框中。
final class ComposerPlaceholderLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Composer 透明根视图：手动布局各层（花朵/胶囊/步骤胶囊/回复气泡/展开卡），负责悬停与右键入口。
final class ComposerRootView: NSView {
    var onHover: ((Bool) -> Void)?
    var onPrimaryClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    private var hoverTracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for theEvent: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onPrimaryClick?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }
}

/// 推理档位胶囊：紧凑显示当前档位（默认/低/中/高），点击循环切换。
final class ReasoningPillControl: NSControl {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    var reasoning: ReasoningEffort = .default {
        didSet { updatePresentation() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.14).cgColor

        icon.image = UITheme.symbol("sparkles", size: 11, weight: .semibold)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updatePresentation()
    }

    required init?(coder: NSCoder) { nil }

    private func updatePresentation() {
        label.stringValue = "推理·\(reasoning.chineseShortName)"
        toolTip = reasoning.pillTooltip
        setAccessibilityLabel("推理档位：\(reasoning.chineseShortName)，\(reasoning.requestBehaviorDescription)")
    }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
}

/// 阶段九 Composer 面板（Esc 由 GlassPanel.onEscape 统一处理）。
final class ConfirmPanel: GlassPanel {}

/// 单轮线程安全状态：SSE 消费线程与串行动作队列消费者并发读写，轮末 barrier 后由任务循环统一合并。
final class RoundExecutionState: @unchecked Sendable {
    struct Snapshot {
        let abortReason: String?
        let stopReason: String?
        let taskStatus: String?
        let finalMessage: String?
        let waitingForUserReason: String?
        let executedCount: Int
        let executedActions: [Action]
        let actionResults: [String]
        let safeActionSummaries: [String]
        let safeOutcomeSummaries: [String]
        let commandResults: [String]
        let historyLines: [String]
        let visibleAnswer: String
        let deferredProgressMessage: String?
        let continuationNotes: [String]
        let actionDurationMs: Double
    }

    private let lock = NSLock()
    private var abortReasonValue: String?
    private var stopReasonValue: String?
    private var taskStatusValue: String?
    private var finalMessageValue: String?
    private var waitingForUserReasonValue: String?
    private var executedCountValue = 0
    private var executedActionsValue: [Action] = []
    private var actionResultsValue: [String] = []
    private var safeActionSummariesValue: [String] = []
    private var safeOutcomeSummariesValue: [String] = []
    private var commandResultsValue: [String] = []
    private var historyLinesValue: [String] = []
    private var visibleAnswerValue = ""
    private var deferredProgressValue: String?
    private var continuationNotesValue: [String] = []
    private var actionDurationMsValue: Double = 0
    /// 连续失败计数跨轮保留（任务级），与改造前的 StreamActionFailureRecovery 语义一致。
    private let recoveryBox: LockedBox<StreamActionFailureRecovery>

    init(recoveryBox: LockedBox<StreamActionFailureRecovery> = LockedBox(StreamActionFailureRecovery())) {
        self.recoveryBox = recoveryBox
    }

    var abortReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return abortReasonValue
    }

    /// 是否应立即丢弃尚未执行的排队动作；可恢复解析错误/截断/预览/解析错误不阻断错误前已入队的完整动作。
    var isExecutionBlocked: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let reason = abortReasonValue else { return false }
        switch reason {
        case "recoverableParseError", "truncated", "parseError", "unexecutedPreview":
            return false
        default:
            return true
        }
    }

    var executedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return executedCountValue
    }

    var executedActions: [Action] {
        lock.lock()
        defer { lock.unlock() }
        return executedActionsValue
    }

    /// 只记录中止原因（不改变本轮收尾状态/消息，不触发释放）：用于 deferredDone/actionLimit/truncated/recoverableParseError。
    func setAbortReasonOnly(_ reason: String) {
        lock.lock()
        if abortReasonValue == nil { abortReasonValue = reason }
        lock.unlock()
    }

    func abort(reason: String, stopReason: String, status: String, message: String? = nil, clearFinalMessage: Bool = false) {
        lock.lock()
        if abortReasonValue == nil {
            abortReasonValue = reason
            stopReasonValue = stopReason
            taskStatusValue = status
            if clearFinalMessage {
                finalMessageValue = ""
            } else if let message {
                finalMessageValue = message
            }
        }
        lock.unlock()
    }

    func setFinalMessage(_ message: String) {
        lock.lock()
        finalMessageValue = message
        lock.unlock()
    }

    func setVisibleAnswer(_ answer: String) {
        lock.lock()
        visibleAnswerValue = answer
        lock.unlock()
    }

    func markDeferredDone(progress: String, line: String, safeOutcome: String) {
        lock.lock()
        deferredProgressValue = progress
        actionResultsValue.append(line)
        safeOutcomeSummariesValue.append(safeOutcome)
        historyLinesValue.append(line)
        if abortReasonValue == nil { abortReasonValue = "deferredDone" }
        lock.unlock()
    }

    func markWaitForUser(reason: String, displayMessage: String, line: String, safeOutcome: String) {
        lock.lock()
        waitingForUserReasonValue = reason
        visibleAnswerValue = displayMessage
        actionResultsValue.append(line)
        safeOutcomeSummariesValue.append(safeOutcome)
        historyLinesValue.append(line)
        if abortReasonValue == nil { abortReasonValue = "waitForUser" }
        if stopReasonValue == nil { stopReasonValue = "等待用户处理" }
        if taskStatusValue == nil { taskStatusValue = TaskCheckpoint.statusPaused }
        finalMessageValue = displayMessage
        lock.unlock()
    }

    func markTruncated(line: String, safeOutcome: String) {
        lock.lock()
        actionResultsValue.append(line)
        safeOutcomeSummariesValue.append(safeOutcome)
        historyLinesValue.append(line)
        if abortReasonValue == nil { abortReasonValue = "truncated" }
        lock.unlock()
    }

    func markActionLimit(line: String, safeOutcome: String) {
        lock.lock()
        actionResultsValue.append(line)
        safeOutcomeSummariesValue.append(safeOutcome)
        historyLinesValue.append(line)
        if abortReasonValue == nil { abortReasonValue = "actionLimit" }
        lock.unlock()
    }

    func recordExecuted(entry: RoundExecutionEntry, line: String, safeAction: String, safeOutcome: String) {
        lock.lock()
        executedCountValue += 1
        executedActionsValue.append(entry.queuedAction.action)
        if case .done(let message) = entry.record.outcome {
            visibleAnswerValue = message
        }
        actionDurationMsValue += max(0, entry.finishedAt.timeIntervalSince(entry.startedAt) * 1000.0)
        if !safeActionSummariesValue.contains(safeAction) {
            safeActionSummariesValue.append(safeAction)
        }
        safeOutcomeSummariesValue.append(safeOutcome)
        actionResultsValue.append(line)
        historyLinesValue.append(line)
        lock.unlock()
    }

    /// 只读动作的 command_result 观测（已脱敏/转义/限长），轮末 barrier 后由任务循环并入 conversation。
    func recordCommandResult(_ rendered: String) {
        lock.lock()
        commandResultsValue.append(rendered)
        lock.unlock()
    }

    /// SSE 侧事件（取消确认/仅模型命令/解析错误反馈）追加记录。
    func appendEventLine(_ line: String, safeAction: String? = nil, safeOutcome: String? = nil, appendHistory: Bool = true) {
        lock.lock()
        actionResultsValue.append(line)
        if let safeAction { safeActionSummariesValue.append(safeAction) }
        if let safeOutcome { safeOutcomeSummariesValue.append(safeOutcome) }
        if appendHistory { historyLinesValue.append(line) }
        lock.unlock()
    }

    func recordRecoverableFeedback(_ feedback: String, safeOutcome: String) {
        lock.lock()
        actionResultsValue.append(feedback)
        safeOutcomeSummariesValue.append(safeOutcome)
        historyLinesValue.append(feedback)
        if !continuationNotesValue.contains(feedback) {
            continuationNotesValue.append(feedback)
        }
        lock.unlock()
    }

    func recordFailure(_ outcome: ExecutionOutcome, action: Action, step: Int) -> StreamActionFailureRecovery.Decision {
        lock.lock()
        defer { lock.unlock() }
        var recovery = recoveryBox.get()
        let decision = recovery.record(outcome, action: action, step: step)
        recoveryBox.set(recovery)
        return decision
    }

    func recordParseError(_ message: String, step: Int) -> StreamActionFailureRecovery.Decision {
        lock.lock()
        defer { lock.unlock() }
        var recovery = recoveryBox.get()
        let decision = recovery.recordParseError(message: message, step: step)
        recoveryBox.set(recovery)
        return decision
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            abortReason: abortReasonValue,
            stopReason: stopReasonValue,
            taskStatus: taskStatusValue,
            finalMessage: finalMessageValue,
            waitingForUserReason: waitingForUserReasonValue,
            executedCount: executedCountValue,
            executedActions: executedActionsValue,
            actionResults: actionResultsValue,
            safeActionSummaries: safeActionSummariesValue,
            safeOutcomeSummaries: safeOutcomeSummariesValue,
            commandResults: commandResultsValue,
            historyLines: historyLinesValue,
            visibleAnswer: visibleAnswerValue,
            deferredProgressMessage: deferredProgressValue,
            continuationNotes: continuationNotesValue,
            actionDurationMs: actionDurationMsValue
        )
    }
}

/// 只读动作写入审计/历史/反馈前的安全格式：复用已有脱敏与限长，避免原文密钥落盘。
enum ReadOnlyPersistenceFormatter {
    static func auditLine(step: Int, action: Action, outcome: ExecutionOutcome) -> String {
        let safeOutcome = ConversationRoundSummary.safeOutcomeSummary(for: action, outcome: outcome)
        return "第\(step)轮 \(action.name) -> \(safeOutcome)"
    }

    static func failureFeedback(step: Int, action: Action, outcome: ExecutionOutcome) -> String {
        let safeOutcome = ConversationRoundSummary.safeOutcomeSummary(for: action, outcome: outcome)
        return "第\(step)轮只读动作「\(action.name)」\(safeOutcome)（已生成 command_result，继续任务）"
    }
}

/// e2e 会话读取规则：优先控制器内存保留的最终会话，再回退断点文件。
enum E2EConversationHook {
    static func latestConversationEntries(lastFinal: [ConversationEntry], checkpoints: [TaskCheckpoint]) -> [ConversationEntry] {
        if !lastFinal.isEmpty { return lastFinal }
        let all = checkpoints.sorted { $0.updatedAt < $1.updatedAt }
        return all.reversed().first { !$0.conversation.isEmpty }?.conversation ?? []
    }
}

/// 悬浮 Composer 控制器：borderless 圆角玻璃、蓝青花瓣标记、状态胶囊、语音波形、确认气泡、菜单栏。
final class OverlayController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSTextFieldDelegate, NSTextViewDelegate, ConfirmationProviding, TaskQueueActionHandling {
    let settingsStore: SettingsStore
    let workspace: WorkspaceStore
    let pauseController = PauseController()
    let recorder = ScreenRecorder()
    let stopController = StopController()
    let checkpointStore: TaskCheckpointStore
    let physicalInputMonitor = PhysicalInputMonitor()
    /// 最近一次非 Skydive 外部应用跟踪（点击/激活时更新，避免 keepFocusInSkydive 时把自身当键盘目标）。
    let externalTargetTracker = ExternalApplicationTracker()
    /// 当前运行任务对应的 Workspace TaskRecord id（用于笔记关联/断点保存）。
    var currentTaskID: UUID?
    /// 本地任务队列（安全单执行，最多 1 个 running；JSON 持久化）。
    let taskQueueStore: TaskQueueStore
    let queueLock = NSLock()
    var taskQueue: TaskQueueStateMachine
    var currentQueuedTaskID: UUID?
    var pendingActivationTaskID: UUID?
    var pendingDismissTaskID: UUID?
    /// 本地 SQLite 存储与事件桥（公开表名照做，其余为本地扩展/本地等价）。
    let localStore: SQLiteLocalStore?
    let localEventResponder: LocalEventResponder?
    let storeMirror: LocalStoreMirror?
    var localMigrationReport: LocalMigrationReport?
    /// 本地遥测（本地模型往返/帧采集/动作耗时，非官方 RTT）。
    let telemetryRecorder = LocalTelemetryRecorder()
    var lastLocalTelemetry: LocalTelemetrySample?

    var settings: SkydiveRESettings
    var dryRun: Bool
    var panel: GlassPanel!
    var statusItem: NSStatusItem?
    var statusPill: StatusPillView!
    var statusHint: NSTextField!
    var inputTextView: ComposerTextView!
    var inputScrollView: NSScrollView!
    var inputPlaceholder: NSTextField!
    var capsuleBackdrop: CapsuleBackdropView!
    var flowerView: BlossomMarkView!
    var stepPill: PillLabelView!
    var replyBubble: PillLabelView!
    var unexecutedPreviewCard: CapsuleBackdropView!
    var unexecutedPreviewTitleLabel: NSTextField!
    var unexecutedPreviewBodyLabel: NSTextField!
    var unexecutedPreviewRetryButton: NSButton!
    var expandedContainer: NSView!
    var moreButton: NSButton!
    var recordButton: NSButton?
    var isComposerExpanded = false
    var isCapsuleHovered = false
    var draftSaveWorkItem: DispatchWorkItem?
    var suppressDraftSave = false
    var micButton: NSButton!
    var sendButton: StopCircleButton!
    var waveform: WaveformView!
    var dryRunButton: NSButton!
    var pauseButton: NSButton!
    var stopButton: NSButton!
    var permissionButton: NSButton!
    var speedControl: SpeedPillControl!
    var reasoningControl: ReasoningPillControl!
    var voiceLabel: NSTextField!
    var voiceIcon: NSImageView!
    var statusText: String = "Ready"
    var statusColor: NSColor = UITheme.accentCyan
    var statusSpinning = false
    var currentTaskPrompt = ""
    var replyText = ""
    var replyIsError = false
    /// 当前待处理/展示的未执行原文预览（只展示，不执行，也不当作回答）。
    var roundUnexecutedPreview: UnexecutedReplyPreview?
    var roundUnexecutedPreviewRetryAvailable = false
    /// 最近一次预览/可见回答/任务状态，供端到端验收读取（正常启动不创建驱动）。
    var lastUnexecutedPreview: UnexecutedReplyPreview?
    var lastVisibleAnswer: String?
    var lastTaskStatus = ""
    var lastTaskEndReason = ""
    var lastTaskFinalMessage = ""
    var lastFormatRetryObservation: String?
    var e2eDriver: E2EScenarioDriver?
    /// 任务级执行器强持有（修 s1 P2-3）：任务结束/释放后快照仍读真实执行器状态。
    var activeInputExecutorForE2E: InputExecutor?
    /// s3_canvas 端到端验收钩子：本轮截图真实像素尺寸与显示器全局 bounds。
    let e2eRoundFramePixel = LockedBox<CGSize?>(nil)
    let e2eRoundDisplayBounds = LockedBox<CGRect?>(nil)
    /// P1-1：完成任务会删除断点，内存保留最近一次最终 conversation 供 e2e 钩子读取。
    let e2eLastFinalConversation = LockedBox<[ConversationEntry]>([])
    /// 当前/最近任务级执行作用域（队列、确认门、打断控制、账本）。
    var activeTaskScope: TaskExecutionScope?
    var hotKey: GlobalHotKey?
    var stopHotKey: GlobalHotKey?
    var controlShiftHotKey: ControlShiftHotKey?

    var voiceController: VoiceInputController?
    var voiceBusy = false
    var voiceIsListening = false
    var voicePTTActive = false
    var voiceGraceUntil: Date?
    var physicalInputGraceUntil: Date?
    var physicalInputAutoPaused = false

    var isVoiceSessionActive: Bool {
        voiceBusy || voiceIsListening || (voiceGraceUntil.map { $0 > Date() } ?? false)
    }

    var running = false
    var runToken = UUID()
    var runTask: Task<Void, Never>?
    var recoveryCheckpoint: TaskCheckpoint?
    var waitingUserResumeTask: Task<Void, Never>?
    var waitingUserResumeToken: UUID?
    let steeringLock = NSLock()
    var currentTaskOrigin: SpeechTaskOrigin = .text
    let steeringQueue = SteeringQueue()
    /// 语音草稿（draftOnly 后按回车提交时仍视为语音任务）。
    var draftedVoiceText: String?
    var speechStatusLabel = ""

    lazy var speechOutput: SpeechOutputController = {
        let controller = SpeechOutputController(config: settings.speechOutputConfig)
        controller.onStateChange = { [weak self] state in
            UIHelpers.runOnMain {
                guard let self else { return }
                switch state {
                case .speaking:
                    self.speechStatusLabel = "播报中"
                case .stopped:
                    self.speechStatusLabel = "已停止"
                case .unavailable:
                    self.speechStatusLabel = "播报不可用"
                case .idle:
                    self.speechStatusLabel = ""
                }
                self.updateVoiceIdleLabel()
            }
        }
        controller.onLog = { [weak self] event in
            self?.workspace.appendAudit(kind: "speech", message: event.auditLine)
        }
        return controller
    }()

    // 确认气泡
    var confirmPanel: ConfirmPanel?
    var confirmTitleLabel: NSTextField?
    var confirmActionLabel: NSTextField?
    var confirmReasonLabel: NSTextField?
    var confirmCountdownLabel: NSTextField?
    var confirmProgress: NSProgressIndicator?
    var confirmAllowButton: NSButton?
    var confirmCancelButton: NSButton?
    var confirmTouchIDButton: NSButton?
    var confirmDeadline: Date?
    var confirmTimer: Timer?
    var confirmEscapeMonitor: Any?
    var confirmCompletion: ((ConfirmationResult) -> Void)?
    var confirmTimeoutText = "确认超时"
    var touchIDInFlight = false

    lazy var auxiliaries: AuxiliaryWindowManager = {
        let manager = AuxiliaryWindowManager(
            settingsStore: settingsStore,
            workspace: workspace,
            onSettingsChanged: { [weak self] in self?.applySettings() },
            onRerunTask: { [weak self] task in
                guard let self else { return }
                self.setComposerText(task)
                self.showPanel()
                self.startTaskFromUI()
            },
            onFillTask: { [weak self] task in
                guard let self else { return }
                self.setComposerText(task)
                self.showPanel()
                self.focusComposerInput()
                self.scheduleDraftSave()
                self.setStatus("Ready", color: UITheme.accentCyan, hint: "已填入提示词，按 Return 键发送")
            },
            onNewTask: { [weak self] in self?.newTaskFromUI() },
            onOpenVoice: { [weak self] in self?.toggleVoice() },
            onStopTask: { [weak self] in self?.stopCurrentTask(source: .button) },
            onResumeTask: { [weak self] taskID in self?.resumeTaskFromHistory(taskID: taskID) },
            currentTaskIDProvider: { [weak self] in
                guard let self else { return nil }
                return self.currentTaskID ?? self.workspace.tasks().first?.id
            },
            queueProvider: { [weak self] in
                self?.queueSnapshot() ?? TaskQueueStateMachine()
            },
            telemetryProvider: { [weak self] in
                self?.telemetryRecorder.all() ?? []
            },
            sqliteProvider: { [weak self] in self?.localStore },
            migrationProvider: { [weak self] in self?.localMigrationReport }
        )
        return manager
    }()

    override init() {
        let store = SettingsStore()
        let loadedSettings = store.settings
        self.settingsStore = store
        let workspace = WorkspaceStore(notesDirectory: loadedSettings.effectiveNotesDirectory)
        self.workspace = workspace
        self.checkpointStore = workspace.checkpointStore
        let queueStore = TaskQueueStore()
        self.taskQueueStore = queueStore
        self.taskQueue = queueStore.load()
        let sqlite = try? SQLiteLocalStore(path: SQLiteLocalStore.defaultPath)
        self.localStore = sqlite
        self.localEventResponder = sqlite.map { LocalEventResponder(store: $0, notesStore: workspace.notesStore, workspace: workspace) }
        self.storeMirror = sqlite.map { LocalStoreMirror(workspace: workspace, store: $0) }
        self.settings = loadedSettings
        self.dryRun = loadedSettings.dryRunByDefault
        super.init()
        self.recorder.onLog = { [weak self] line in
            self?.workspace.appendAudit(kind: "recording", message: line)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = settingsStore.settings
        dryRun = settings.dryRunByDefault
        speechOutput.updateConfiguration(settings.speechOutputConfig)
        setupStatusItem()
        setupPanel()
        restoreStoredDraft()
        refreshHotKeys()
        stopController.installMonitors()
        showPanel()
        updateVoiceIdleLabel()
        loadRecoveryCheckpoint()
        setupPhysicalInputMonitor()
        // 默认启动物理输入监听；无 Input Monitoring 权限时仅写审计、不弹 TCC。
        _ = physicalInputMonitor.start()
        bootstrapLocalServices()
        if OnboardingState.shouldAutoShow(settings) {
            // 延后到主循环空闲时展示，避免阻塞启动/热键注册；完成标记保证只自动弹一次。
            DispatchQueue.main.async { [weak self] in
                self?.auxiliaries.showOnboarding()
            }
        }
        if ProcessInfo.processInfo.environment["SKYDIVE_UI_SMOKE"] == "1" {
            Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
                guard let self else { return }
                if ProcessInfo.processInfo.environment["SKYDIVE_UI_SMOKE_LONG_STATUS"] == "1" {
                    // 仅冒烟取证：注入长错误/长设备名，确认不会把 Composer 窗口撑大。
                    self.setStatus(
                        "Voice unavailable",
                        color: .systemOrange,
                        hint: "没有检测到麦克风声音（当前输入设备：蓝牙耳麦（16000Hz））。蓝牙耳机可能没有采音；请在 系统设置 → 声音 → 输入 切换到内置麦克风，或设置环境变量 SKYDIVE_AUDIO_INPUT=内置 后重试。本次未发送任何内容。"
                    )
                    self.voiceLabel.stringValue = "语音就绪 · 超长设备名称测试截断（蓝牙）"
                    self.panel.contentView?.layoutSubtreeIfNeeded()
                }
                self.auxiliaries.showSettings()
                self.auxiliaries.showHistory()
                self.auxiliaries.showNotes()
                self.auxiliaries.showFeedback()
                self.auxiliaries.showDiagnostics()
                fputs("UI_SMOKE_COMPOSER=\(NSStringFromRect(self.panel.frame))\n", stderr)
                let visible = NSApp.windows.filter { $0.isVisible }
                let desc = visible.map { "\(type(of: $0)) \(NSStringFromRect($0.frame))" }.joined(separator: " | ")
                fputs("UI_SMOKE_VISIBLE=\(visible.count) \(desc)\n", stderr)
            }
            Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { _ in
                fputs("UI_SMOKE_DONE\n", stderr)
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["SKYDIVE_UI_TEST_CONFIRM"] == "1" {
            // 仅测试/取证钩子：在 UI 进程内弹一次确认气泡，不注入任何键鼠；等待超时或 Esc 取消。
            Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
                guard let self else { return }
                fputs("UI_CONFIRM_TEST_PRESENT main=\(NSStringFromRect(NSScreen.main?.frame ?? .zero)) screens=\(NSScreen.screens.map { NSStringFromRect($0.frame) })\n", stderr)
                DispatchQueue.global().async { [weak self] in
                    guard let self else { return }
                    let result = self.confirm(action: .key("cmd+space"), title: "确认测试钩子", reason: "按键可能触发回车提交、删除、关闭或退出", timeoutSeconds: self.settings.confirmationTimeoutSeconds)
                    fputs("UI_CONFIRM_TEST_RESULT=\(result)\n", stderr)
                }
            }
        }
        if let rawScenario = ProcessInfo.processInfo.environment["SKYDIVE_E2E_SCENARIO"] {
            let scenario = rawScenario.trimmingCharacters(in: .whitespacesAndNewlines)
            if !scenario.isEmpty {
                let driver = E2EScenarioDriver(controller: self, scenario: scenario)
                e2eDriver = driver
                driver.start()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelWaitingUserAutoResume()
        // 退出前释放所有按住的键鼠与等待中的确认。
        activeTaskScope?.finishTask()
        activeInputExecutorForE2E?.releaseAllHeldInputs()
        // 退出前同步落盘草稿（debounce 中的最后一次输入不丢；运行中 steering 不污染草稿）。
        draftSaveWorkItem?.cancel()
        draftSaveWorkItem = nil
        if inputTextView != nil, ComposerInputRules.shouldPersistDraft(isRunning: running) {
            workspace.saveComposerDraft(composerText)
        }
        speechOutput.stop(reason: "app_terminate")
        if running {
            let all = checkpointStore.all()
            for var cp in all where cp.status == TaskCheckpoint.statusRunning {
                if let currentTaskID, cp.taskID != currentTaskID { continue }
                cp.wasPaused = true
                cp.status = TaskCheckpoint.statusPaused
                cp.updatedAt = Date()
                checkpointStore.save(cp)
            }
        }
        physicalInputMonitor.stop()
        stopController.removeMonitors()
        if stopController.requestStop(source: .appQuit) {
            appendStopAudit("停止请求 source=\(StopController.StopSource.appQuit.rawValue)")
        }
        pauseController.requestStop()
        recorder.stopNow()
        if let monitor = confirmEscapeMonitor {
            NSEvent.removeMonitor(monitor)
        }
        hotKey?.unregister()
        stopHotKey?.unregister()
        controlShiftHotKey?.unregister()
        controlShiftHotKey = nil
    }

    // MARK: - 菜单栏

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = BlossomMarkView.menuBarImage(size: 18)
            button.imagePosition = .imageOnly
            button.toolTip = "Skydive RE 菜单栏"
            button.setAccessibilityLabel("Skydive RE 菜单栏")
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for spec in AppMenuCatalog.statusMenu {
            guard let command = spec.command, !spec.isSeparator else {
                menu.addItem(.separator())
                continue
            }
            let menuItem = NSMenuItem(title: spec.title, action: #selector(menuCommandTriggered(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = command.rawValue
            menuItem.isEnabled = spec.isEnabled
            menu.addItem(menuItem)
        }
        item.menu = menu
        statusItem = item
    }

    private var dockMenu: NSMenu?

    private func currentMenuState() -> AppMenuState {
        let combo = KeyCombo(keyCode: settings.launcherShortcutKeyCode, modifiers: settings.launcherShortcutModifiers)
        return AppMenuState(
            hasRecoveryCheckpoint: recoveryCheckpoint != nil,
            composerVisible: panel?.isVisible == true,
            launcherVisible: auxiliaries.isLauncherVisible,
            voiceBusy: voiceBusy,
            running: running,
            paused: pauseController.isPaused,
            recording: recorder.recording,
            inkCapturing: InkCaptureController.shared.isCapturing,
            launcherShortcutDisplay: combo.displayString
        )
    }

    private func populate(_ menu: NSMenu, specs: [AppMenuItemSpec]) {
        menu.removeAllItems()
        for spec in specs {
            guard let command = spec.command, !spec.isSeparator else {
                menu.addItem(.separator())
                continue
            }
            let menuItem = NSMenuItem(title: spec.title, action: #selector(menuCommandTriggered(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = command.rawValue
            menuItem.isEnabled = spec.isEnabled
            menu.addItem(menuItem)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let state = currentMenuState()
        let specs = (menu === dockMenu) ? AppMenuCatalog.dockItems(state: state) : AppMenuCatalog.statusItems(state: state)
        let byCommand = Dictionary(uniqueKeysWithValues: specs.compactMap { spec -> (AppMenuCommand, AppMenuItemSpec)? in
            guard let command = spec.command else { return nil }
            return (command, spec)
        })
        for item in menu.items {
            guard let raw = item.representedObject as? String,
                  let command = AppMenuCommand(rawValue: raw),
                  let spec = byCommand[command] else { continue }
            item.title = spec.title
            item.isEnabled = spec.isEnabled
        }
    }

    /// Dock 右键菜单：不改 .accessory 激活策略；单击 Dock 行为保持不变。
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu(title: "Skydive RE")
        menu.delegate = self
        menu.autoenablesItems = false
        populate(menu, specs: AppMenuCatalog.dockItems(state: currentMenuState()))
        dockMenu = menu
        return menu
    }

    @objc private func menuCommandTriggered(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let command = AppMenuCommand(rawValue: raw) else { return }
        performMenuCommand(command)
    }

    private func performMenuCommand(_ command: AppMenuCommand) {
        switch command.effect {
        case .resumeInterrupted: resumeInterruptedTask()
        case .toggleComposer: togglePanelVisibility()
        case .newTask: newTaskFromUI()
        case .toggleLauncher: auxiliaries.toggleLauncher()
        case .openLauncher: auxiliaries.showLauncher()
        case .toggleVoice: toggleVoice()
        case .pauseTask: pauseTask()
        case .resumeTask: resumeTask()
        case .stopTask: stopCurrentTask(source: .menu)
        case .toggleRecording: toggleRecordingAction()
        case .toggleInkCapture: toggleInkCaptureAction()
        case .openHistory: auxiliaries.showHistory()
        case .openNotes: auxiliaries.showNotes()
        case .openModelConfig: auxiliaries.showSettings(focusModelConfig: true)
        case .openSettings: auxiliaries.showSettings()
        case .openPermissions: auxiliaries.showPermissions()
        case .openFeedback: auxiliaries.showFeedback()
        case .openDiagnostics: auxiliaries.showDiagnostics()
        case .quit:
            stopCurrentTask(source: .appQuit)
            NSApp.terminate(nil)
        }
    }

    private func toggleInkCaptureAction() {
        if InkCaptureController.shared.isCapturing {
            if let session = InkCaptureController.shared.stop() {
                workspace.appendAudit(kind: "ink", message: "桌面手绘结束，已保存会话 \(session.id.uuidString)（\(session.strokeCount) 笔）")
                setStatus("Ready", color: UITheme.accentBlue, hint: "桌面手绘已保存（\(session.strokeCount) 笔）")
            } else {
                workspace.appendAudit(kind: "ink", message: "桌面手绘结束（无新笔迹）")
                setStatus("Ready", color: UITheme.accentBlue, hint: "桌面手绘结束")
            }
        } else {
            InkCaptureController.shared.start()
            workspace.appendAudit(kind: "ink", message: "开始桌面手绘（菜单入口，不占用 Ctrl+Shift）")
            setStatus("Ready", color: UITheme.accentBlue, hint: "桌面手绘中：拖动绘制，右键/Esc 完成")
        }
    }

    private func toggleRecordingAction() {
        defer { updateRecordButtonAppearance() }
        if recorder.recording {
            recorder.stopNow()
            return
        }
        var snapshot = settingsStore.settings
        snapshot.saveTaskRecordings = true
        guard let directory = recorder.start(settings: snapshot) else {
            workspace.appendAudit(kind: "recording", message: "手动录制启动失败（请检查录制目录/权限）")
            setStatus("Recording", color: .systemOrange, hint: "录制启动失败（请检查录制目录/权限）")
            return
        }
        workspace.appendAudit(kind: "recording", message: "手动录制开始: \(directory.path)")
    }

    // MARK: - Composer 面板

    private func setupPanel() {
        let glass = GlassPanel(size: UITheme.composerSize)
        glass.contentMinSize = NSSize(width: ComposerMetrics.width, height: ComposerMetrics.baseHeight)
        let initialMaxContentHeight = ComposerMetrics.panelHeight(
            forText: "",
            expanded: true,
            showsFlower: true,
            showsStep: true,
            showsReply: true
        ) + ComposerMetrics.maxGrowth
        glass.contentMaxSize = NSSize(
            width: ComposerMetrics.expandedWidth,
            height: max(initialMaxContentHeight, 1200)
        )
        glass.onEscape = { [weak self] in self?.handleComposerEscape() }
        glass.onKeyStateChange = { [weak self] _ in self?.updateCapsuleFocus() }
        panel = glass

        // 透明根视图：不再使用整块玻璃卡片，胶囊/花朵/回复气泡各自带材质与阴影。
        let root = ComposerRootView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        root.onHover = { [weak self] hovered in
            guard let self else { return }
            self.isCapsuleHovered = hovered
            self.updateMoreButtonAppearance()
        }
        root.onPrimaryClick = { [weak self] in self?.focusComposerInput() }
        root.onRightClick = { [weak self] in self?.toggleMore() }
        glass.contentView = root

        // 运行/监听态：花朵在上、状态胶囊在下（距菜单栏默认 12pt）。
        flowerView = BlossomMarkView()
        flowerView.translatesAutoresizingMaskIntoConstraints = true
        flowerView.isHidden = true
        root.addSubview(flowerView)

        // 输入/状态胶囊：半透明磨砂 + 聚焦蓝色描边。
        capsuleBackdrop = CapsuleBackdropView(style: .input)
        capsuleBackdrop.translatesAutoresizingMaskIntoConstraints = true
        capsuleBackdrop.onClick = { [weak self] in self?.focusComposerInput() }
        capsuleBackdrop.onRightClick = { [weak self] in self?.toggleMore() }
        root.addSubview(capsuleBackdrop)

        // 多行输入：胶囊内纵向增长/滚动，宽度固定 292 不横向变宽。
        inputScrollView = NSScrollView()
        inputScrollView.translatesAutoresizingMaskIntoConstraints = true
        inputScrollView.drawsBackground = false
        inputScrollView.borderType = .noBorder
        inputScrollView.hasVerticalScroller = true
        inputScrollView.hasHorizontalScroller = false
        inputScrollView.autohidesScrollers = true
        inputScrollView.scrollerStyle = .overlay
        root.addSubview(inputScrollView)

        inputTextView = ComposerTextView(frame: NSRect(x: 0, y: 0, width: ComposerMetrics.textWidth, height: ComposerMetrics.lineHeight()), textContainer: nil)
        inputTextView.isEditable = true
        inputTextView.isSelectable = true
        inputTextView.isRichText = false
        inputTextView.allowsUndo = true
        inputTextView.drawsBackground = false
        inputTextView.textColor = .labelColor
        inputTextView.font = .systemFont(ofSize: ComposerMetrics.fontSize, weight: .regular)
        inputTextView.textContainerInset = .zero
        inputTextView.textContainer?.lineFragmentPadding = 0
        inputTextView.textContainer?.widthTracksTextView = true
        inputTextView.textContainer?.containerSize = NSSize(width: ComposerMetrics.textWidth, height: .greatestFiniteMagnitude)
        inputTextView.isHorizontallyResizable = false
        inputTextView.isVerticallyResizable = true
        inputTextView.autoresizingMask = [.width]
        inputTextView.minSize = NSSize(width: 0, height: 0)
        inputTextView.maxSize = NSSize(width: ComposerMetrics.textWidth, height: .greatestFiniteMagnitude)
        inputTextView.setAccessibilityLabel("任务输入框")
        inputTextView.setAccessibilityPlaceholderValue(ComposerStatusPresentation.idlePlaceholder)
        inputTextView.onFirstResponderChange = { [weak self] focused in
            guard let self else { return }
            self.updateCapsuleFocus()
            if focused { self.resetInputStatusIfIdle() }
        }
        inputTextView.onMouseDown = { [weak self] in self?.resetInputStatusIfIdle() }
        inputTextView.delegate = self
        inputTextView.dropHandler = { [weak self] pasteboard in
            self?.handleComposerDrop(pasteboard: pasteboard) ?? false
        }
        inputScrollView.documentView = inputTextView

        inputPlaceholder = ComposerPlaceholderLabel(labelWithString: ComposerStatusPresentation.idlePlaceholder)
        inputPlaceholder.font = .systemFont(ofSize: ComposerMetrics.fontSize, weight: .regular)
        inputPlaceholder.textColor = .secondaryLabelColor
        inputPlaceholder.lineBreakMode = .byTruncatingTail
        inputPlaceholder.usesSingleLineMode = true
        inputPlaceholder.translatesAutoresizingMaskIntoConstraints = true
        root.addSubview(inputPlaceholder)

        // 右侧麦克风图标（输入态保留，无花朵、无停止按钮）。
        let mic = CapsuleIconButton()
        mic.translatesAutoresizingMaskIntoConstraints = true
        mic.image = UITheme.symbol("mic", size: 16, weight: .medium)
        mic.contentTintColor = .labelColor
        mic.toolTip = ComposerStatusPresentation.idlePlaceholder
        mic.setAccessibilityLabel("语音输入")
        mic.target = self
        mic.action = #selector(micClicked)
        root.addSubview(mic)
        micButton = mic

        // 最右黑色圆形停止按钮（白方块）：仅运行/监听态显示。
        let stopCircle = StopCircleButton()
        stopCircle.translatesAutoresizingMaskIntoConstraints = true
        stopCircle.toolTip = "停止任务"
        stopCircle.setAccessibilityLabel("停止任务")
        stopCircle.target = self
        stopCircle.action = #selector(primaryStopClicked)
        stopCircle.isHidden = true
        root.addSubview(stopCircle)
        sendButton = stopCircle

        // 更多入口：默认隐藏（保持官方胶囊外观），悬停胶囊或展开时显示；右键胶囊也能切换。
        let more = CapsuleIconButton()
        more.translatesAutoresizingMaskIntoConstraints = true
        more.image = UITheme.symbol("ellipsis", size: 13, weight: .medium)
        more.contentTintColor = .secondaryLabelColor
        more.toolTip = "更多（历史与启动器、设置、推理档位、语音、录制）"
        more.setAccessibilityLabel("更多选项")
        more.target = self
        more.action = #selector(toggleMore)
        more.isHidden = true
        root.addSubview(more)
        moreButton = more

        // 主胶囊下方的较小步骤胶囊（官方示例：Modeling a prop plane）。
        stepPill = PillLabelView(
            style: .secondary,
            fontSize: ComposerMetrics.secondaryFontSize,
            weight: .medium,
            horizontalPadding: ComposerMetrics.secondaryHorizontalPadding,
            textColor: UITheme.isDark ? .white : .labelColor,
            verticalPadding: ComposerMetrics.secondaryVerticalPadding,
            minimumHeight: ComposerMetrics.secondaryHeight,
            minimumWidth: 120
        )
        stepPill.translatesAutoresizingMaskIntoConstraints = true
        stepPill.isHidden = true
        stepPill.setAccessibilityLabel("当前执行步骤")
        root.addSubview(stepPill)

        // 独立黑色回复气泡（可显示红字），不撑成大卡片。
        replyBubble = PillLabelView(
            style: .reply,
            fontSize: ComposerMetrics.replyFontSize,
            weight: .semibold,
            horizontalPadding: ComposerMetrics.replyHorizontalPadding,
            textColor: .white,
            verticalPadding: ComposerMetrics.replyVerticalPadding,
            minimumHeight: ComposerMetrics.replyHeight,
            minimumWidth: ComposerMetrics.replyMinWidth
        )
        replyBubble.translatesAutoresizingMaskIntoConstraints = true
        replyBubble.isHidden = true
        replyBubble.setAccessibilityLabel("回复")
        root.addSubview(replyBubble)

        // 未执行原文预览卡：只展示，不执行原文，也不把原文当作 done 回答；提供一键格式纠错重试。
        let previewCard = CapsuleBackdropView(style: .card, cornerRadius: 16)
        previewCard.translatesAutoresizingMaskIntoConstraints = true
        previewCard.isHidden = true
        root.addSubview(previewCard)
        unexecutedPreviewCard = previewCard

        let previewTitle = UIHelpers.label("未执行原文预览 · 仅展示，不会执行", size: 12, weight: .semibold, color: .labelColor)
        previewTitle.translatesAutoresizingMaskIntoConstraints = true
        previewTitle.lineBreakMode = .byTruncatingTail
        previewCard.addSubview(previewTitle)
        unexecutedPreviewTitleLabel = previewTitle

        let previewBody = NSTextField(wrappingLabelWithString: "")
        previewBody.font = .systemFont(ofSize: 12, weight: .regular)
        previewBody.textColor = .secondaryLabelColor
        previewBody.isEditable = false
        previewBody.isSelectable = true
        previewBody.lineBreakMode = .byTruncatingTail
        previewBody.maximumNumberOfLines = 6
        previewBody.cell?.lineBreakMode = .byTruncatingTail
        previewBody.cell?.wraps = true
        previewBody.cell?.isScrollable = false
        previewBody.cell?.truncatesLastVisibleLine = true
        previewBody.translatesAutoresizingMaskIntoConstraints = true
        previewCard.addSubview(previewBody)
        unexecutedPreviewBodyLabel = previewBody

        let retry = NSButton(title: "格式纠错重试", target: self, action: #selector(retryUnexecutedPreviewClicked))
        retry.translatesAutoresizingMaskIntoConstraints = true
        retry.isBordered = false
        retry.wantsLayer = true
        retry.layer?.cornerRadius = 14
        retry.layer?.backgroundColor = UITheme.accentBlue.withAlphaComponent(0.9).cgColor
        retry.attributedTitle = NSAttributedString(string: "格式纠错重试", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        retry.setAccessibilityLabel("格式纠错重试")
        previewCard.addSubview(retry)
        unexecutedPreviewRetryButton = retry

        // 「更多」展开卡：历史/启动器、设置、推理档位、速度、语音状态、录制、Dry run、权限等。
        let card = CapsuleBackdropView(style: .card, cornerRadius: 20)
        card.translatesAutoresizingMaskIntoConstraints = true
        card.isHidden = true
        root.addSubview(card)
        expandedContainer = card

        let expandedStack = NSStackView()
        expandedStack.orientation = .vertical
        expandedStack.alignment = .leading
        expandedStack.spacing = 8
        expandedStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(expandedStack)
        NSLayoutConstraint.activate([
            expandedStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            expandedStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            expandedStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            expandedStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8
        topRow.distribution = .fill
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let title = UIHelpers.label("Skydive RE", size: 14, weight: .semibold, color: .labelColor)
        title.setContentHuggingPriority(.required, for: .horizontal)
        speedControl = SpeedPillControl()
        speedControl.target = self
        speedControl.action = #selector(cycleSpeed)
        speedControl.speed = settings.modelSpeed
        reasoningControl = ReasoningPillControl()
        reasoningControl.target = self
        reasoningControl.action = #selector(cycleReasoning)
        reasoningControl.reasoning = settings.reasoningEffort

        let launcherButton = UIHelpers.iconButton(symbol: "clock.arrow.circlepath", tooltip: "启动面板（历史与快捷操作）", target: self, action: #selector(openLauncher))
        let notesButton = UIHelpers.iconButton(symbol: "note.text", tooltip: "笔记", target: self, action: #selector(openNotes))
        let settingsButton = UIHelpers.iconButton(symbol: "gearshape", tooltip: "设置", target: self, action: #selector(openSettings))
        recordButton = UIHelpers.iconButton(symbol: "record.circle", tooltip: "开始/停止录制", target: self, action: #selector(toggleRecordingButton))
        let dismissButton = UIHelpers.iconButton(symbol: "xmark", tooltip: "隐藏输入框", target: self, action: #selector(dismissPanelAction))

        topRow.addArrangedSubview(title)
        topRow.addArrangedSubview(speedControl)
        topRow.addArrangedSubview(reasoningControl)
        topRow.addArrangedSubview(UIHelpers.spacer())
        topRow.addArrangedSubview(recordButton!)
        topRow.addArrangedSubview(launcherButton)
        topRow.addArrangedSubview(notesButton)
        topRow.addArrangedSubview(settingsButton)
        topRow.addArrangedSubview(dismissButton)
        expandedStack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: expandedStack.widthAnchor).isActive = true

        let statusRow = NSStackView()
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.distribution = .fill
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusPill = StatusPillView()
        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.setContentHuggingPriority(.required, for: .horizontal)
        statusPill.update(text: ComposerStatusPresentation.displayStatus("Ready"), color: UITheme.accentCyan)
        statusHint = UIHelpers.label(ComposerStatusPresentation.idlePlaceholder, size: 12, weight: .regular, color: .secondaryLabelColor)
        statusHint.lineBreakMode = .byTruncatingTail
        statusHint.usesSingleLineMode = true
        statusHint.maximumNumberOfLines = 1
        statusHint.cell?.truncatesLastVisibleLine = true
        statusHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusHint.setContentHuggingPriority(NSLayoutConstraint.Priority(251), for: .horizontal)
        let statusSpacer = UIHelpers.spacer()
        statusSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        statusRow.addArrangedSubview(statusPill)
        statusRow.addArrangedSubview(statusHint)
        statusRow.addArrangedSubview(statusSpacer)
        expandedStack.addArrangedSubview(statusRow)
        statusRow.widthAnchor.constraint(equalTo: expandedStack.widthAnchor).isActive = true

        waveform = WaveformView()
        waveform.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            waveform.widthAnchor.constraint(equalToConstant: 32),
            waveform.heightAnchor.constraint(equalToConstant: 22)
        ])

        let bottomRow = NSStackView()
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8
        bottomRow.distribution = .fill
        bottomRow.translatesAutoresizingMaskIntoConstraints = false

        dryRunButton = UIHelpers.pillButton(title: "实时", symbol: "circle.fill", target: self, action: #selector(toggleDryRun))
        styleDryRunButton()
        voiceIcon = NSImageView(image: UITheme.symbol("mic.fill", size: 11, weight: .medium) ?? NSImage())
        voiceIcon.contentTintColor = .secondaryLabelColor
        voiceIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            voiceIcon.widthAnchor.constraint(equalToConstant: 14),
            voiceIcon.heightAnchor.constraint(equalToConstant: 14)
        ])
        voiceIcon.setContentHuggingPriority(.required, for: .horizontal)
        voiceIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        voiceLabel = UIHelpers.label("", size: 12, weight: .regular, color: .secondaryLabelColor)
        voiceLabel.lineBreakMode = .byTruncatingTail
        voiceLabel.usesSingleLineMode = true
        voiceLabel.maximumNumberOfLines = 1
        voiceLabel.cell?.truncatesLastVisibleLine = true
        voiceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(251), for: .horizontal)
        permissionButton = UIHelpers.pillButton(title: "权限", symbol: "lock.shield", target: self, action: #selector(openPermissions))
        pauseButton = UIHelpers.pillButton(title: "暂停", symbol: "pause.fill", target: self, action: #selector(pauseClicked))
        stopButton = UIHelpers.pillButton(title: "停止", symbol: "stop.fill", target: self, action: #selector(stopClicked))
        styleStopButton()
        stylePauseButton()

        let bottomSpacer = UIHelpers.spacer()
        bottomSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        bottomRow.addArrangedSubview(dryRunButton)
        bottomRow.addArrangedSubview(waveform)
        bottomRow.addArrangedSubview(voiceIcon)
        bottomRow.addArrangedSubview(voiceLabel)
        bottomRow.addArrangedSubview(bottomSpacer)
        bottomRow.addArrangedSubview(permissionButton)
        bottomRow.addArrangedSubview(pauseButton)
        bottomRow.addArrangedSubview(stopButton)
        expandedStack.addArrangedSubview(bottomRow)
        bottomRow.widthAnchor.constraint(equalTo: expandedStack.widthAnchor).isActive = true
        bottomSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true

        updateMoreButtonAppearance()
        updateRecordButtonAppearance()
        positionPanel()
        refreshComposerPresentation()
    }

    private func styleDryRunButton() {
        guard let dryRunButton else { return }
        let title = dryRun ? "演练" : "实时"
        let dot = dryRun ? NSColor.systemOrange : UITheme.accentCyan
        dryRunButton.layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.14).cgColor
        dryRunButton.layer?.borderWidth = 1
        dryRunButton.layer?.borderColor = UITheme.cardStroke.cgColor
        UIHelpers.setPillButtonContent(dryRunButton, title: title, symbol: "circle.fill", color: .labelColor, symbolSize: 7)
        dryRunButton.contentTintColor = dot
        dryRunButton.toolTip = dryRun
            ? "演练：只决策并打印动作，不注入输入。点击切换到实时。"
            : "实时：动作直接注入执行；受保护应用和危险快捷键会被阻断。点击切换到演练。"
    }

    private func stylePauseButton() {
        guard let pauseButton else { return }
        let paused = pauseController.isPaused
        let color: NSColor = running ? .labelColor : .secondaryLabelColor
        UIHelpers.setPillButtonContent(
            pauseButton,
            title: paused ? "继续" : "暂停",
            symbol: paused ? "play.fill" : "pause.fill",
            color: color
        )
        pauseButton.isEnabled = running
        pauseButton.alphaValue = 1.0
    }

    private func styleStopButton() {
        guard let stopButton else { return }
        let active = running
        stopButton.layer?.backgroundColor = (active ? NSColor.systemRed.withAlphaComponent(0.86) : NSColor(calibratedWhite: 0.5, alpha: 0.14)).cgColor
        stopButton.layer?.borderWidth = active ? 0 : 1
        stopButton.layer?.borderColor = UITheme.cardStroke.cgColor
        let color: NSColor = active ? .white : .secondaryLabelColor
        UIHelpers.setPillButtonContent(stopButton, title: "停止", symbol: "stop.fill", color: color)
        stopButton.isEnabled = active
        stopButton.alphaValue = 1.0
    }

    private var composerText: String {
        inputTextView?.string ?? ""
    }

    private func setComposerText(_ text: String) {
        guard let inputTextView else { return }
        let wasSuppressed = suppressDraftSave
        suppressDraftSave = true
        if inputTextView.string != text {
            inputTextView.string = text
            inputTextView.undoManager?.removeAllActions()
        }
        suppressDraftSave = wasSuppressed
        inputTextView.frame.size.width = ComposerMetrics.textWidth
        updateComposerChrome()
    }

    private var showsStatusStack: Bool {
        ComposerStatusPresentation.showsStatusStack(
            rawStatus: statusText,
            running: running,
            voiceBusy: voiceBusy,
            voiceIsListening: voiceIsListening
        )
    }

    private var showsStopCircle: Bool {
        running || voiceBusy || voiceIsListening
    }

    private var showsStepPill: Bool {
        showsStatusStack && running && !currentTaskPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsReplyBubble: Bool {
        !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsUnexecutedPreview: Bool {
        roundUnexecutedPreview != nil
    }

    private static let previewTitleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let previewBodyFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let previewHorizontalPadding: CGFloat = 14
    private static let previewTitleHeight: CGFloat = 18
    private static let previewButtonHeight: CGFloat = 28
    private static let previewGap: CGFloat = 6
    private static let previewButtonGap: CGFloat = 8
    private static let previewMaxBodyHeight: CGFloat = 144

    private func unexecutedPreviewReasonText(_ reason: UnexecutedReplyReason) -> String {
        switch reason {
        case .proseWithoutDone: return "无有效命令或 done"
        case .textAfterDone: return "done 之后的未执行文字"
        }
    }

    /// 未执行原文预览卡高度：与 `layoutUnexecutedPreviewContents` 使用同一套留白和折行宽度。
    private func unexecutedPreviewCardHeight(maxWidth: CGFloat, maxHeight: CGFloat? = nil) -> CGFloat {
        guard let preview = roundUnexecutedPreview else { return 0 }
        let innerWidth = max(1, maxWidth - Self.previewHorizontalPadding * 2)
        let textWidth = max(1, innerWidth - ComposerMetrics.pillCellHorizontalInset)
        let measuredBody = ComposerMetrics.textHeight(
            forText: preview.text,
            width: textWidth,
            font: Self.previewBodyFont
        )
        let bodyHeight = min(
            max(ComposerMetrics.lineHeight(font: Self.previewBodyFont), ceil(measuredBody)),
            Self.previewMaxBodyHeight
        )
        let chrome = Self.previewHorizontalPadding * 2
            + Self.previewTitleHeight
            + Self.previewGap
            + Self.previewButtonGap
            + Self.previewButtonHeight
        let desired = ceil(chrome + bodyHeight)
        guard let maxHeight else { return desired }
        return min(desired, max(0, maxHeight))
    }

    private func layoutUnexecutedPreviewContents(in card: NSView) {
        guard let title = unexecutedPreviewTitleLabel,
              let body = unexecutedPreviewBodyLabel,
              let retry = unexecutedPreviewRetryButton else { return }
        let width = card.bounds.width
        let height = card.bounds.height
        guard width > 0, height > 0 else {
            title.frame = .zero
            body.frame = .zero
            retry.frame = .zero
            return
        }
        let pad = Self.previewHorizontalPadding
        let innerWidth = max(1, width - pad * 2)
        let buttonWidth = min(innerWidth, max(96, ceil(retry.intrinsicContentSize.width) + 28))
        retry.frame = NSRect(x: pad, y: pad, width: buttonWidth, height: Self.previewButtonHeight)

        let titleTop = height - pad
        let titleHeight = min(Self.previewTitleHeight, max(0, titleTop))
        let titleFrame = NSRect(x: pad, y: titleTop - titleHeight, width: innerWidth, height: titleHeight)
        title.frame = titleFrame

        let bodyTop = titleFrame.minY - Self.previewGap
        let bodyBottom = retry.frame.maxY + Self.previewButtonGap
        let bodyHeight = min(Self.previewMaxBodyHeight, max(0, bodyTop - bodyBottom))
        body.frame = NSRect(x: pad, y: bodyTop - bodyHeight, width: innerWidth, height: bodyHeight)
    }

    private var primaryStatusText: String {
        ComposerStatusPresentation.primaryText(
            rawStatus: statusText,
            running: running,
            voiceBusy: voiceBusy,
            voiceIsListening: voiceIsListening
        )
    }

    private var placeholderText: String {
        ComposerStatusPresentation.placeholder(
            rawStatus: statusText,
            running: running,
            voiceBusy: voiceBusy,
            voiceIsListening: voiceIsListening
        )
    }

    private func updateComposerChrome() {
        refreshComposerPresentation()
    }

    private func updateComposerHeight() {
        applyComposerSize(preserveTop: true)
        layoutComposer()
    }

    private func updateSendButtonState() {
        refreshComposerPresentation()
    }

    /// 刷新官方形态的展示状态：输入胶囊 / 花朵+状态胶囊 / 步骤胶囊 / 回复气泡 / 停止圆钮 / 更多入口。
    private func refreshComposerPresentation() {
        UIHelpers.runOnMain { [weak self] in
            guard let self else { return }
            let showsStack = self.showsStatusStack
            let placeholder = self.placeholderText
            let stopVisible = self.showsStopCircle

            self.capsuleBackdrop?.style = showsStack ? .status : .input
            self.flowerView?.isHidden = !showsStack

            if let inputPlaceholder = self.inputPlaceholder {
                inputPlaceholder.stringValue = placeholder
                inputPlaceholder.alignment = showsStack ? .center : .left
                inputPlaceholder.textColor = showsStack ? .labelColor : .secondaryLabelColor
                inputPlaceholder.isHidden = !self.composerText.isEmpty
            }
            self.inputTextView?.setAccessibilityPlaceholderValue(placeholder)
            let editable = !self.running || self.settings.typeToSkydiveWhileRunning
            if self.inputTextView?.isEditable != editable {
                self.inputTextView?.isEditable = editable
            }

            if let stopCircle = self.sendButton {
                stopCircle.isHidden = !stopVisible
                stopCircle.isEnabled = stopVisible
                stopCircle.alphaValue = 1.0
                stopCircle.toolTip = self.running ? "停止任务" : "停止语音/任务"
                stopCircle.setAccessibilityLabel(self.running ? "停止任务" : "停止语音")
            }

            if let stepPill = self.stepPill {
                stepPill.isHidden = !self.showsStepPill
                if self.showsStepPill {
                    stepPill.update(text: self.currentTaskPrompt, tooltip: self.currentTaskPrompt)
                }
            }

            if let replyBubble = self.replyBubble {
                let replyVisible = self.showsReplyBubble
                replyBubble.isHidden = !replyVisible
                if replyVisible {
                    replyBubble.textColor = self.replyIsError ? .systemRed : .white
                    replyBubble.update(text: self.replyText, tooltip: self.replyText)
                }
            }

            if let previewCard = self.unexecutedPreviewCard {
                let previewVisible = self.showsUnexecutedPreview
                previewCard.isHidden = !previewVisible
                if let preview = self.roundUnexecutedPreview, previewVisible {
                    let reasonText = self.unexecutedPreviewReasonText(preview.reason)
                    let title = "未执行原文预览 · 仅展示，不会执行 · \(reasonText) · 第 \(preview.step) 步 · \(preview.rawLineCount) 行"
                    self.unexecutedPreviewTitleLabel?.stringValue = title
                    self.unexecutedPreviewTitleLabel?.toolTip = title
                    self.unexecutedPreviewBodyLabel?.stringValue = preview.text
                    self.unexecutedPreviewBodyLabel?.toolTip = preview.text
                    let canRetry = !self.running && self.roundUnexecutedPreviewRetryAvailable
                    self.unexecutedPreviewRetryButton?.isEnabled = canRetry
                    self.unexecutedPreviewRetryButton?.alphaValue = canRetry ? 1.0 : 0.55
                }
            }

            self.expandedContainer?.isHidden = !self.isComposerExpanded
            self.updateMoreButtonAppearance()
            self.updateCapsuleFocus()
            self.applyComposerSize(preserveTop: true)
            self.layoutComposer()
        }
    }

    /// 按官方布局纵向排列：花朵 → 主胶囊 → 步骤胶囊 → 回复气泡 → 展开卡；主胶囊始终 292 宽并水平居中。
    private func layoutComposer() {
        guard let root = panel?.contentView, let capsuleBackdrop, let flowerView,
              let inputScrollView, let inputTextView, let inputPlaceholder,
              let micButton, let sendButton, let moreButton,
              let stepPill, let replyBubble, let previewCard = unexecutedPreviewCard else { return }

        let width = root.bounds.width
        let text = composerText
        var y: CGFloat = 0

        if !flowerView.isHidden {
            flowerView.frame = NSRect(
                x: round((width - ComposerMetrics.flowerWidth) / 2),
                y: y,
                width: ComposerMetrics.flowerWidth,
                height: ComposerMetrics.flowerHeight
            )
            y += ComposerMetrics.flowerHeight + ComposerMetrics.flowerGap
        } else {
            flowerView.frame = .zero
        }

        let capsuleHeight = ComposerMetrics.inputCardHeight(forText: text)
        let capsuleX = round((width - ComposerMetrics.width) / 2)
        let capsuleFrame = NSRect(x: capsuleX, y: y, width: ComposerMetrics.width, height: capsuleHeight)
        capsuleBackdrop.frame = capsuleFrame

        let textFrame = ComposerMetrics.capsuleTextFrame(in: capsuleFrame, forText: text)
        inputScrollView.frame = textFrame
        if abs(inputTextView.frame.size.width - ComposerMetrics.textWidth) > 0.5 || abs(inputTextView.frame.size.height - textFrame.height) > 0.5 {
            inputTextView.frame = NSRect(x: 0, y: 0, width: ComposerMetrics.textWidth, height: textFrame.height)
        }
        let placeholderHeight = ComposerMetrics.lineHeight()
        inputPlaceholder.frame = NSRect(
            x: textFrame.minX,
            y: capsuleFrame.minY + round((capsuleHeight - placeholderHeight) / 2),
            width: ComposerMetrics.textWidth,
            height: placeholderHeight
        )

        let controlRects = ComposerMetrics.capsuleControlRects(in: capsuleFrame, showsStop: showsStopCircle)
        sendButton.frame = controlRects.stop
        sendButton.isHidden = !showsStopCircle
        micButton.frame = controlRects.mic
        moreButton.frame = controlRects.more
        y += capsuleHeight

        if !stepPill.isHidden {
            y += ComposerMetrics.secondaryGap
            let stepMaxWidth = ComposerMetrics.secondaryMaxWidth(forPanelWidth: width)
            let stepSize = stepPill.fittedSize(maxWidth: stepMaxWidth)
            stepPill.frame = NSRect(
                x: round((width - stepSize.width) / 2),
                y: y,
                width: stepSize.width,
                height: stepSize.height
            )
            y += stepSize.height
        } else {
            stepPill.frame = .zero
        }

        if !replyBubble.isHidden {
            y += ComposerMetrics.replyGap
            let replyMaxWidth = ComposerMetrics.replyMaxWidth(forPanelWidth: width)
            let expandedTailHeight = (expandedContainer?.isHidden == false)
                ? ComposerMetrics.expandedGap + ComposerMetrics.expandedCardHeight
                : 0
            let previewTailHeight: CGFloat = {
                guard !previewCard.isHidden else { return 0 }
                let previewWidth = ComposerMetrics.replyMaxWidth(forPanelWidth: width)
                let minimumPreview = unexecutedPreviewCardHeight(maxWidth: previewWidth, maxHeight: 88)
                return ComposerMetrics.replyGap + minimumPreview
            }()
            let maxReplyHeight = availableComposerHeight(for: visibleComposerFrame()).map { available in
                max(ComposerMetrics.replyHeight, available - (y + expandedTailHeight + previewTailHeight))
            }
            let replySize = replyBubble.fittedSize(maxWidth: replyMaxWidth, maxHeight: maxReplyHeight)
            replyBubble.frame = NSRect(
                x: round((width - replySize.width) / 2),
                y: y,
                width: replySize.width,
                height: replySize.height
            )
            y += replySize.height
        } else {
            replyBubble.frame = .zero
        }

        if !previewCard.isHidden {
            y += ComposerMetrics.replyGap
            let previewWidth = ComposerMetrics.replyMaxWidth(forPanelWidth: width)
            let expandedTailHeight = (expandedContainer?.isHidden == false)
                ? ComposerMetrics.expandedGap + ComposerMetrics.expandedCardHeight
                : 0
            let maxCardHeight = availableComposerHeight(for: visibleComposerFrame()).map { available in
                max(64, available - (y + expandedTailHeight))
            }
            let cardHeight = unexecutedPreviewCardHeight(maxWidth: previewWidth, maxHeight: maxCardHeight)
            previewCard.frame = NSRect(
                x: round((width - previewWidth) / 2),
                y: y,
                width: previewWidth,
                height: cardHeight
            )
            layoutUnexecutedPreviewContents(in: previewCard)
            y += cardHeight
        } else {
            previewCard.frame = .zero
        }

        if let card = expandedContainer, !card.isHidden {
            y += ComposerMetrics.expandedGap
            let cardWidth = ComposerMetrics.expandedWidth
            card.frame = NSRect(x: round((width - cardWidth) / 2), y: y, width: cardWidth, height: ComposerMetrics.expandedCardHeight)
            card.layoutSubtreeIfNeeded()
        } else {
            expandedContainer?.frame = .zero
        }
        root.layoutSubtreeIfNeeded()
        inputTextView.scrollRangeToVisible(inputTextView.selectedRange())
    }

    private func visibleComposerFrame() -> NSRect? {
        (panel?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    private func availableComposerHeight(for visible: NSRect?) -> CGFloat? {
        guard let visible else { return nil }
        return max(
            ComposerMetrics.baseHeight,
            visible.height - CGFloat(settings.composerTopOffset) - ComposerMetrics.screenBottomMargin
        )
    }

    /// 所有 Composer 面板尺寸计算共用同一入口：长回复/错误气泡自动换行增高，超过屏幕可用高度时按上限收缩，保证不超出屏幕。
    private func composerPanelSize(fitting visible: NSRect? = nil) -> NSSize {
        let targetVisible = visible ?? visibleComposerFrame()
        let base = ComposerMetrics.panelSize(
            forText: composerText,
            expanded: isComposerExpanded,
            showsFlower: showsStatusStack,
            showsStep: showsStepPill,
            showsReply: showsReplyBubble,
            stepText: currentTaskPrompt,
            replyText: replyText
        )
        let previewWidth = ComposerMetrics.replyMaxWidth(forPanelWidth: base.width)
        let previewDesired = showsUnexecutedPreview
            ? ComposerMetrics.replyGap + unexecutedPreviewCardHeight(maxWidth: previewWidth)
            : 0
        let desired = NSSize(width: base.width, height: base.height + previewDesired)
        guard let available = availableComposerHeight(for: targetVisible),
              desired.height > available,
              showsReplyBubble || showsUnexecutedPreview else { return desired }
        let withoutReply = ComposerMetrics.panelSize(
            forText: composerText,
            expanded: isComposerExpanded,
            showsFlower: showsStatusStack,
            showsStep: showsStepPill,
            showsReply: false,
            stepText: currentTaskPrompt
        )
        let minimumPreview = showsUnexecutedPreview
            ? ComposerMetrics.replyGap + unexecutedPreviewCardHeight(maxWidth: previewWidth, maxHeight: 88)
            : 0
        let maxReplyHeight = max(
            ComposerMetrics.replyHeight,
            available - withoutReply.height - minimumPreview - ComposerMetrics.replyGap
        )
        let fittedBase = ComposerMetrics.panelSize(
            forText: composerText,
            expanded: isComposerExpanded,
            showsFlower: showsStatusStack,
            showsStep: showsStepPill,
            showsReply: showsReplyBubble,
            stepText: currentTaskPrompt,
            replyText: replyText,
            maxReplyHeight: maxReplyHeight
        )
        var fittedHeight = fittedBase.height + previewDesired
        if fittedHeight > available, showsUnexecutedPreview {
            let remainingPreview = max(0, available - fittedBase.height - ComposerMetrics.replyGap)
            let previewHeight = unexecutedPreviewCardHeight(maxWidth: previewWidth, maxHeight: remainingPreview)
            fittedHeight = fittedBase.height + ComposerMetrics.replyGap + previewHeight
        }
        return NSSize(width: fittedBase.width, height: min(available, fittedHeight))
    }

    private func preparePanelFrame(_ panel: NSPanel, size: NSSize) {
        if panel.contentMaxSize.height < size.height || panel.contentMaxSize.width < size.width {
            panel.contentMaxSize = NSSize(
                width: max(panel.contentMaxSize.width, size.width),
                height: max(panel.contentMaxSize.height, size.height)
            )
        }
    }

    /// 计算并应用面板尺寸；扩大/缩小时保持顶部边缘不动（顶部居中），并限制在屏幕可见区域内。
    private func applyComposerSize(preserveTop: Bool) {
        guard let panel else { return }
        let visible = visibleComposerFrame()
        let size = composerPanelSize(fitting: visible)
        let centerX = visible?.midX ?? panel.frame.midX
        let top = visible.map { $0.maxY - CGFloat(settings.composerTopOffset) } ?? panel.frame.maxY
        let y = visible.map { max($0.minY + ComposerMetrics.screenBottomMargin, top - size.height) }
            ?? (top - size.height)
        preparePanelFrame(panel, size: size)
        let target = NSRect(
            x: round(centerX - size.width / 2),
            y: y,
            width: size.width,
            height: size.height
        )
        if panel.frame != target {
            panel.setFrame(target, display: panel.isVisible)
        }
    }

    private func updateCapsuleFocus() {
        let focused = panel?.isKeyWindow == true && panel?.firstResponder === inputTextView
        capsuleBackdrop?.focused = focused
    }

    @objc private func retryUnexecutedPreviewClicked() {
        performUnexecutedPreviewRetry()
    }

    /// 端到端验收钩子：走与「格式纠错重试」按钮完全相同的路径。
    func triggerFormatRetryForE2E() {
        UIHelpers.runOnMain { [weak self] in
            self?.performUnexecutedPreviewRetry()
        }
    }

    /// 格式纠错只追加 role=user, kind=format_retry 观察并恢复原断点；原文绝不执行，也不当作 done。
    private func performUnexecutedPreviewRetry() {
        guard !running, let preview = roundUnexecutedPreview else { return }
        // 修 s1 P2-4：只使用与当前预览同一轮对齐的可恢复断点，不再回退全库最新断点或旧任务预览。
        guard var cp = recoveryCheckpoint, cp.isRecoverable, cp.step == preview.step else {
            workspace.appendAudit(kind: "format-retry", message: "无法格式纠错重试：没有与当前预览同一轮对齐的可恢复断点")
            setStatus("Ready", color: .systemOrange, hint: "未执行原文预览已保留；当前任务没有可恢复断点，无法重试")
            return
        }
        let reasonText = unexecutedPreviewReasonText(preview.reason)
        let instruction = "上一轮模型输出为未执行原文预览（原因：\(reasonText)，第 \(preview.step) 步，\(preview.rawLineCount) 行）。原文未执行，也没有当作回答。请仅用合法官方命令或 done <简短回答> 重新输出；不要直接输出无标记文字，也不要执行下面这段原文。"
        let observation = instruction + "\n未执行原文预览：\n" + preview.text
        var conversation = LocalConversation()
        conversation.importEntries(cp.conversation)
        conversation.appendUserObservation(observation, kind: "format_retry")
        cp.conversation = conversation.entries
        cp.status = TaskCheckpoint.statusPaused
        cp.wasPaused = true
        cp.updatedAt = Date()
        checkpointStore.save(cp)
        recoveryCheckpoint = cp
        lastFormatRetryObservation = observation
        if let store = localStore {
            let sessionID = cp.taskID.flatMap { store.historySessionID(forTaskID: $0) }
                ?? store.historySessionID(forCheckpointID: cp.id)
                ?? "task:\(cp.id)"
            try? store.appendHistoryEntry(
                sessionID: sessionID,
                role: "user",
                kind: "format_retry",
                text: observation,
                metadata: [
                    "checkpoint_id": cp.id,
                    "preview_reason": preview.reason.rawValue,
                    "step": String(preview.step)
                ]
            )
        }
        workspace.appendAudit(
            kind: "format-retry",
            message: "已追加 format_retry 观察并恢复任务（原文未执行、未当作回答）：第\(preview.step)步，\(preview.rawLineCount)行，原因=\(preview.reason.rawValue)"
        )
        roundUnexecutedPreview = nil
        roundUnexecutedPreviewRetryAvailable = false
        refreshComposerPresentation()
        resumeTaskFromCheckpoint(cp)
    }

    /// 端到端驱动提交固定任务：仍走真实 `startTask` 入口。
    func runE2ETask(prompt: String, dryRun: Bool = false) {
        UIHelpers.runOnMain { [weak self] in
            guard let self, !self.running else { return }
            self.startTask(prompt: prompt, dryRun: dryRun)
        }
    }

    /// 端到端结束时释放可能保持的键鼠（当前由运行中的执行器持有）。
    func releaseAllHeldInputsForE2E() {
        UIHelpers.runOnMain { [weak self] in
            guard let self else { return }
            if let scope = self.activeTaskScope {
                _ = scope.releaseAllHeldInputs()
            } else {
                _ = self.activeInputExecutorForE2E?.releaseAllHeldInputs()
            }
        }
    }

    func heldInputSnapshotForE2E() -> (heldKeys: [String], heldMouseButtons: [String], transientKeys: [String], transientMouseButtons: [String]) {
        guard let executor = activeInputExecutorForE2E else { return ([], [], [], []) }
        let snapshot = executor.heldInputSnapshot()
        return (snapshot.keys, snapshot.mouseButtons, snapshot.transientKeys, snapshot.transientMouseButtons)
    }

    /// 端到端验收钩子：停止当前任务（覆盖 stop 释放路径）。
    func stopTaskForE2E() {
        UIHelpers.runOnMain { [weak self] in
            self?.stopCurrentTask(source: .button)
        }
    }

    /// 端到端验收钩子：模拟 Esc 取消确认面板并释放按住的键鼠。
    func cancelConfirmationForE2E() {
        UIHelpers.runOnMain { [weak self] in
            guard let self else { return }
            _ = self.activeTaskScope?.confirmationBroker.cancelAll(reason: "Esc 取消")
            self.finishConfirmation(.cancel("Esc 取消"))
            _ = self.activeTaskScope?.releaseAllHeldInputs()
        }
    }

    /// 端到端验收钩子：通过真实队列切换任务（覆盖切换释放路径）。
    func switchTaskForE2E(prompt: String) {
        UIHelpers.runOnMain { [weak self] in
            guard let self, let queued = self.enqueuePrompt(prompt, dryRun: true) else { return }
            _ = self.activateTask(id: queued.id.uuidString)
        }
    }

    /// 端到端验收钩子：仅 `SKYDIVE_E2E_SCENARIO` 驱动调用，绕过权限注入物理输入。
    @discardableResult
    func injectPhysicalInputForE2E(_ kind: String = "键盘") -> Bool {
        physicalInputMonitor.injectForE2E(kind)
    }

    /// 端到端验收钩子：优先读取控制器内存中的最终会话，再回退最近一次断点会话。
    func latestConversationEntriesForE2E() -> [ConversationEntry] {
        E2EConversationHook.latestConversationEntries(
            lastFinal: e2eLastFinalConversation.get(),
            checkpoints: checkpointStore.all()
        )
    }

    @objc private func capsuleBackgroundClicked() {
        focusComposerInput()
    }

    @objc private func primaryStopClicked() {
        if running {
            stopCurrentTask(source: .button)
            return
        }
        if let controller = voiceController, voiceBusy || voiceIsListening {
            controller.cancel()
        }
        voiceBusy = false
        voiceIsListening = false
        voicePTTActive = false
        voiceGraceUntil = nil
        waveform.active = false
        speechOutput.setListening(false)
        updateMicButton(listening: false)
        setStatus("Ready", color: UITheme.accentCyan, hint: ComposerStatusPresentation.idlePlaceholder)
    }

    /// 空闲时把错误/状态胶囊切回正常输入态（例如语音失败后的 Voice unavailable）。
    private func resetInputStatusIfIdle() {
        guard !running, !voiceBusy, !voiceIsListening else { return }
        guard !["", "Ready", "Dropped"].contains(statusText) else { return }
        setStatus("Ready", color: UITheme.accentCyan, hint: ComposerStatusPresentation.idlePlaceholder)
    }

    private func focusComposerInput() {
        guard let panel, let inputTextView else { return }
        // 语音失败等错误状态不能把输入胶囊永久锁成状态胶囊：空闲时点输入框应回到正常输入态。
        resetInputStatusIfIdle()
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !panel.isKeyWindow {
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
        }
        if panel.firstResponder !== inputTextView {
            panel.makeFirstResponder(inputTextView)
        }
        // 应用激活是异步的：下一轮 runloop 再确认 key window 与 firstResponder（防止点击只激活 App 却留在非 key 面板）。
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, let inputTextView = self.inputTextView else { return }
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            if !panel.isKeyWindow {
                panel.makeKeyAndOrderFront(nil)
                panel.orderFrontRegardless()
            }
            if panel.isKeyWindow, panel.firstResponder !== inputTextView {
                panel.makeFirstResponder(inputTextView)
            }
        }
    }

    @objc private func toggleMore() {
        isComposerExpanded.toggle()
        refreshComposerPresentation()
        focusComposerInput()
    }

    private func updateMoreButtonAppearance() {
        guard let moreButton else { return }
        let symbol = isComposerExpanded ? "chevron.down" : "ellipsis"
        moreButton.image = UITheme.symbol(symbol, size: 13, weight: .medium)
        moreButton.toolTip = isComposerExpanded
            ? "收起更多（历史、设置、推理档位、语音等）"
            : "更多（历史与启动器、设置、推理档位、语音、录制）"
        moreButton.setAccessibilityLabel(isComposerExpanded ? "收起更多选项" : "更多选项")
        moreButton.isHidden = !(isComposerExpanded || isCapsuleHovered)
    }

    private func updateRecordButtonAppearance() {
        guard let recordButton else { return }
        let active = recorder.recording
        recordButton.image = UITheme.symbol(active ? "stop.circle" : "record.circle", size: 13, weight: .medium)
        recordButton.toolTip = active ? "停止录制" : "开始录制"
        recordButton.setAccessibilityLabel(active ? "停止录制" : "开始录制")
    }

    @objc private func toggleRecordingButton() {
        toggleRecordingAction()
        updateRecordButtonAppearance()
    }

    private func scheduleDraftSave() {
        guard !suppressDraftSave,
              inputTextView != nil,
              ComposerInputRules.shouldPersistDraft(isRunning: running) else { return }
        draftSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard ComposerInputRules.shouldPersistDraft(isRunning: self.running) else { return }
            self.workspace.saveComposerDraft(self.composerText)
        }
        draftSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func flushDraftNow() {
        draftSaveWorkItem?.cancel()
        draftSaveWorkItem = nil
        guard ComposerInputRules.shouldPersistDraft(isRunning: running) else { return }
        workspace.saveComposerDraft(composerText)
    }

    private func clearStoredDraft() {
        draftSaveWorkItem?.cancel()
        draftSaveWorkItem = nil
        if !running {
            workspace.clearComposerDraft()
        }
    }

    private func restoreStoredDraft() {
        let draft = workspace.composerDraft()
        guard !draft.isEmpty else { return }
        setComposerText(draft)
    }

    private func handleComposerEscape() {
        let intent = ComposerInputRules.escapeIntent(text: composerText, isRunning: running)
        switch intent {
        case .clearDraft:
            setComposerText("")
            draftedVoiceText = nil
            if !running {
                clearStoredDraft()
                setStatus("Ready", color: UITheme.accentCyan, hint: ComposerStatusPresentation.idlePlaceholder)
            } else {
                setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "输入缓冲已清空，任务仍在运行")
            }
        case .hideComposer:
            hidePanel()
        }
    }

    private func handleComposerDrop(pasteboard: NSPasteboard) -> Bool {
        guard !running || settings.typeToSkydiveWhileRunning else {
            setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "任务运行中，未启用运行中输入，已忽略拖放")
            return true
        }
        let text = pasteboard.string(forType: .string)
        var urls: [URL] = []
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] {
            urls = objects.map { $0 as URL }
        }
        let outcomes = ComposerDropValidator.process(text: text, fileURLs: urls)
        guard !outcomes.isEmpty else { return false }
        var additions: [String] = []
        var rejection: String?
        for outcome in outcomes {
            switch outcome {
            case .insertText(let value):
                additions.append(value)
            case .insertPath(let path):
                additions.append(path)
            case .reject(let reason):
                rejection = reason
            }
        }
        if !additions.isEmpty {
            var updated = composerText
            if !updated.isEmpty && !updated.hasSuffix("\n") { updated += "\n" }
            updated += additions.joined(separator: "\n")
            setComposerText(updated)
            if ComposerInputRules.shouldPersistDraft(isRunning: running) {
                saveDraftNow()
            }
            focusComposerInput()
            if running {
                setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "已插入补充内容，按 Return 发送给运行中的任务")
            } else {
                setStatus("Ready", color: UITheme.accentCyan, hint: "已插入拖放内容")
            }
        }
        if let rejection {
            setStatus("Dropped", color: .systemOrange, hint: rejection)
            workspace.appendAudit(kind: "composer", message: "拖放被拒绝：\(rejection)")
        }
        return true
    }

    private func saveDraftNow() {
        draftSaveWorkItem?.cancel()
        draftSaveWorkItem = nil
        guard ComposerInputRules.shouldPersistDraft(isRunning: running) else { return }
        workspace.saveComposerDraft(composerText)
    }

    private func positionPanel() {
        guard let panel else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = composerPanelSize(fitting: visible)
        let x = round(visible.midX - size.width / 2)
        let y = max(
            visible.minY + ComposerMetrics.screenBottomMargin,
            visible.maxY - CGFloat(settings.composerTopOffset) - size.height
        )
        preparePanelFrame(panel, size: size)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        layoutComposer()
    }

    /// 兜底：紧凑胶囊宽度固定 292（展开「更多」时 520）；高度随多行文本/状态栈/步骤/动态换行回复增长，并限制在屏幕可见区域内。
    private func enforceComposerSize() {
        guard let panel else { return }
        let visible = visibleComposerFrame()
        let size = composerPanelSize(fitting: visible)
        let top = visible.map { min(panel.frame.maxY, $0.maxY - 8) } ?? panel.frame.maxY
        let y = visible.map { max($0.minY + ComposerMetrics.screenBottomMargin, top - size.height) }
            ?? (top - size.height)
        var frame = panel.frame
        frame.size = size
        frame.origin.y = y
        preparePanelFrame(panel, size: size)
        if panel.frame != frame {
            panel.setFrame(frame, display: panel.isVisible)
        }
        layoutComposer()
    }

    func showPanel() {
        // 后台/LaunchServices 启动时，didFinishLaunching/applicationDidFinishLaunching 阶段
        // 应用可能还未激活、窗口还没成为 key window；同步尝试后在后续几轮主循环重试激活并恢复输入焦点。
        NSApp.activate(ignoringOtherApps: true)
        positionPanel()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        let retryFocus: () -> Void = { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            self.focusComposerInput()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.positionPanel()
            self.enforceComposerSize()
            retryFocus()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: retryFocus)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: retryFocus)
    }

    private func togglePanelVisibility() {
        guard let panel else { return }
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func hidePanel() {
        if running && !settings.keepSessionsActiveWhenHidden {
            stopCurrentTask(source: .hidePanel)
        }
        if !running {
            flushDraftNow()
        }
        panel.orderOut(nil)
    }

    private func setStatus(_ text: String, color: NSColor, spinning: Bool = false, hint: String? = nil) {
        UIHelpers.runOnMain {
            guard ComposerStatusPresentation.shouldApplyStatus(
                text,
                running: self.running,
                paused: self.pauseController.isPaused
            ) else { return }
            self.statusText = text
            self.statusColor = color
            self.statusSpinning = spinning
            self.statusPill?.update(text: ComposerStatusPresentation.displayStatus(text), color: color, spinning: spinning)
            if let hint {
                self.statusHint?.stringValue = hint
                self.statusHint?.toolTip = hint
            }
            self.refreshComposerPresentation()
        }
    }

    private func voiceEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let explicit = (env["SKYDIVE_AUDIO_INPUT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let configured = settings.audioInputDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        if explicit.isEmpty && !configured.isEmpty {
            env["SKYDIVE_AUDIO_INPUT"] = configured
        }
        return env
    }

    private func updateVoiceIdleLabel(ready: Bool = true) {
        let text = voiceIdleLabelText(ready: ready)
        let env = voiceEnvironment()
        let detail = AudioInputDeviceInfo.effectiveInputSummary(environment: env)
        let transport = VoiceTransport.defaultTransport(environment: env, settings: settingsStore.settings)
        let systemDefault = AudioInputDeviceInfo.defaultInputDeviceInfo()?.summary ?? "未检测到"
        let speechLine = "TTS：\(settings.speechOutputPolicy.chineseDescription)，状态：\(speechOutput.currentState.statusLabel)"
        let tip = "语音通道：\(transport.summary)\n麦克风：\(detail)\n系统默认输入：\(systemDefault)\n\(speechLine)\n完整输入设备可在 设置 → 麦克风 查看（仅应用内选择，不改系统设置）"
        UIHelpers.runOnMain {
            self.voiceLabel?.stringValue = text
            self.voiceLabel?.toolTip = tip
            self.enforceComposerSize()
        }
    }

    private func voiceIdleLabelText(ready: Bool = true) -> String {
        let short = AudioInputDeviceInfo.effectiveInputShortLabel(environment: voiceEnvironment())
        let base = UITheme.voiceBadgeText(ready: ready, shortLabel: short)
        if !speechStatusLabel.isEmpty {
            return base + " · " + speechStatusLabel
        }
        return base
    }

    // MARK: - 热键

    private func refreshHotKeys() {
        let launcher = KeyCombo(keyCode: settings.launcherShortcutKeyCode, modifiers: settings.launcherShortcutModifiers)
        let stop = KeyCombo(keyCode: settings.stopShortcutKeyCode, modifiers: settings.stopShortcutModifiers)
        // 应用内全局快捷键：按住 Ctrl + Shift 说话（任意 app 前台/后台/被遮挡可用；不替代已配置快捷键，不改系统键盘设置）。
        if settings.controlShiftPTTEnabled {
            if controlShiftHotKey == nil {
                controlShiftHotKey = ControlShiftHotKey(
                    onPress: { [weak self] in self?.startVoiceFromPTT() },
                    onRelease: { [weak self] in self?.finishVoiceFromPTT() }
                )
                if let hotKey = controlShiftHotKey {
                    let im = PhysicalInputPermission.isListeningAuthorized ? "已授权" : "未授权"
                    let ax = PermissionService.status().accessibilityText
                    workspace.appendAudit(
                        kind: "input",
                        message: "Ctrl + Shift 应用内全局热键后端已注册：\(hotKey.registrationSummary)（输入监控=\(im)，辅助功能=\(ax)）"
                    )
                } else {
                    workspace.appendAudit(kind: "input", message: "Ctrl + Shift 应用内全局热键注册失败，使用菜单或已配置快捷键触发语音")
                }
            }
        } else if let hotKey = controlShiftHotKey {
            hotKey.unregister()
            controlShiftHotKey = nil
            workspace.appendAudit(kind: "input", message: "Ctrl + Shift 应用内全局快捷键已关闭（可在设置中重新开启）")
        }
        if settings.launcherShortcutEnabled {
            if hotKey == nil {
                hotKey = GlobalHotKey(keyCode: launcher.keyCode, modifiers: launcher.modifiers) { [weak self] in self?.toggleVoice() }
            }
        } else {
            hotKey?.unregister()
            hotKey = nil
        }
        if settings.stopShortcutEnabled {
            if stopHotKey == nil {
                stopHotKey = GlobalHotKey(keyCode: stop.keyCode, modifiers: stop.modifiers) { [weak self] in self?.stopCurrentTask(source: .hotkey) }
            }
        } else {
            stopHotKey?.unregister()
            stopHotKey = nil
        }
    }

    private func setupPhysicalInputMonitor() {
        physicalInputMonitor.onPhysicalInputEvent = { [weak self] detection in
            UIHelpers.runOnMain {
                self?.handlePhysicalInputTakeover(kind: detection.kind, at: detection.timestamp)
            }
        }
        physicalInputMonitor.onStateChange = { [weak self] message in
            UIHelpers.runOnMain {
                self?.workspace.appendAudit(kind: "input", message: message)
            }
        }
    }

    /// 物理输入默认接管：打断本轮、丢弃剩余动作、取消确认、释放键鼠、取消当前流；不整任务暂停、不弹窗。
    private func handlePhysicalInputTakeover(kind: String, at date: Date) {
        guard let scope = activeTaskScope else { return }
        let shouldTakeOver = PhysicalInputTakeoverPolicy.shouldTakeOver(
            running: running,
            pauseOnPhysicalInput: settings.pauseOnPhysicalInput,
            voiceActive: isVoiceSessionActive,
            alreadyPausedOrInterrupted: pauseController.isPaused || scope.runControl.isInterrupted,
            graceUntil: physicalInputGraceUntil,
            now: date
        )
        guard shouldTakeOver else { return }
        let monotonic = ProcessInfo.processInfo.systemUptime
        let interruption = RoundInterruption.physicalInput(at: date, monotonic: monotonic)
        guard scope.runControl.interruptRound(interruption) else { return }
        // 固定顺序：打断锁存 → 丢弃待执行动作 → 取消确认 → 释放键鼠 → 当前流随 interrupt 标志取消。
        _ = scope.actionQueue.discardPending()
        _ = scope.confirmationBroker.cancelQueued(upTo: .max, reason: "物理输入接管")
        _ = scope.releaseAllHeldInputs()
        finishConfirmation(.cancel("物理输入接管"))
        workspace.appendAudit(
            kind: "input",
            message: "物理\(kind)输入接管：已打断当前轮、丢弃剩余动作、取消确认并释放按住键鼠，等待新帧后继续（不整任务暂停）"
        )
    }

    // MARK: - 本地队列 / SQLite / 遥测（本地等价，不接官方云服务）

    func queueSnapshot() -> TaskQueueStateMachine {
        queueLock.lock()
        defer { queueLock.unlock() }
        return taskQueue
    }

    private func persistQueueLocked() {
        _ = taskQueueStore.save(taskQueue)
    }

    private func refreshQueueUI() {
        DispatchQueue.main.async { [weak self] in
            self?.auxiliaries.refreshQueue()
        }
    }

    private func bootstrapLocalServices() {
        // 本地 SQLite：先备份再事务迁移旧 JSON/Markdown/检查点；幂等失败可重试。
        if let store = localStore {
            if store.stateValue(forKey: "legacy_migration_done") != "1" {
                let report = store.migrateFromLegacy(
                    workspacePath: workspace.path,
                    notesDirectory: workspace.notesDirectory,
                    checkpointPath: checkpointStore.path
                )
                localMigrationReport = report
                let line = "SQLite 本地迁移 status=\(report.status) inserted=\(report.totalInserted) skipped=\(report.skippedExisting) backup=\(report.backupPath ?? "-") \(report.message)"
                workspace.appendAudit(kind: "storage", message: line)
                store.saveAudit(kind: "migration", message: line)
                if report.succeeded {
                    try? store.setStateValue("1", forKey: "legacy_migration_done")
                }
            } else {
                localMigrationReport = LocalMigrationReport(status: "noop", message: "已在本机完成过旧数据迁移（幂等跳过）")
            }
        }
        // 本地 tool.call 回调分发接上当前队列/遥测快照。
        if let responder = localEventResponder {
            responder.toolDispatcher.queueProvider = { [weak self] in self?.queueSnapshot().tasks ?? [] }
            responder.toolDispatcher.telemetryProvider = { [weak self] in self?.telemetryRecorder.latest() }
        }
        // 启动后用 workspace 快照覆盖 SQLite tasks/note_files 镜像（迁移完成后执行一次）。
        storeMirror?.syncAll()
        // 上次进程异常退出遗留的 running 队列项没有实际执行者，转为可恢复的 stopped，避免卡住单执行。
        queueLock.lock()
        let staleRunning = taskQueue.tasks.filter { $0.status == .running }
        for item in staleRunning {
            _ = taskQueue.finish(id: item.id, status: .stopped, summary: "应用重启，原运行任务已停止（保留断点可恢复）")
        }
        if !staleRunning.isEmpty { persistQueueLocked() }
        queueLock.unlock()
        refreshQueueUI()
    }

    /// 恢复任务/断点关联的画布：切到目标画布、还原独立窗口几何并确保可见。
    private func restoreTaskCanvas(id: String?, geometry: CanvasGeometry?) {
        guard let id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let apply = {
            let overlay = AnnotationOverlayController.shared
            _ = overlay.switchCanvas(id: id)
            if let geometry {
                _ = overlay.updateCanvasGeometry(canvasID: id, geometry: geometry)
            }
            _ = overlay.setCanvasVisible(canvasID: id, visible: true)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func currentCanvasSnapshot() -> (id: String, geometry: CanvasGeometry?) {
        let descriptor = AnnotationOverlayController.shared.currentCanvasDescriptor
        return (descriptor.id.uuidString, descriptor.geometry)
    }

    @discardableResult
    private func enqueuePrompt(_ rawPrompt: String, dryRun: Bool, title: String? = nil) -> QueuedTask? {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }
        let maxSteps = dryRun ? 1 : TaskStepBudget.unlimited
        let canvasSnapshot = currentCanvasSnapshot()
        queueLock.lock()
        let item = taskQueue.enqueue(
            title: title,
            prompt: prompt,
            dryRun: dryRun,
            maxSteps: maxSteps,
            canvasID: canvasSnapshot.id,
            canvasGeometry: canvasSnapshot.geometry
        )
        if item != nil { persistQueueLocked() }
        let pending = taskQueue.pendingCount
        queueLock.unlock()
        guard let item else { return nil }
        let line = "任务已加入本地队列：\(item.title)（安全单执行，同一时间最多 1 个运行；当前排队 \(pending) 项）"
        workspace.appendAudit(kind: "queue", message: line)
        localStore?.saveAudit(kind: "queue", message: line)
        refreshQueueUI()
        return item
    }

    @discardableResult
    private func beginQueueTask(prompt: String, dryRun: Bool, maxSteps: Int, checkpoint: TaskCheckpoint, explicitID: UUID?) -> UUID? {
        queueLock.lock()
        defer { queueLock.unlock() }
        var qid: UUID?
        if let explicitID, let existing = taskQueue.task(id: explicitID) {
            qid = existing.id
            if taskQueue.markRunning(id: existing.id) == false, existing.status == .paused || existing.status == .stopped || existing.status == .queued {
                _ = taskQueue.activate(id: existing.id)
            }
            _ = taskQueue.updateProgress(id: existing.id, checkpointID: checkpoint.id, summary: "")
        } else if let matched = taskQueue.tasks.first(where: { $0.checkpointID == checkpoint.id || ($0.workspaceTaskID != nil && $0.workspaceTaskID == checkpoint.taskID) }) {
            qid = matched.id
            if taskQueue.markRunning(id: matched.id) == false, matched.status == .paused || matched.status == .stopped || matched.status == .queued {
                _ = taskQueue.activate(id: matched.id)
            }
            _ = taskQueue.updateProgress(id: matched.id, checkpointID: checkpoint.id, summary: "")
        } else if let item = taskQueue.enqueue(
            prompt: prompt,
            dryRun: dryRun,
            maxSteps: maxSteps,
            checkpointID: checkpoint.id,
            workspaceTaskID: checkpoint.taskID,
            canvasID: checkpoint.canvasID ?? AnnotationOverlayController.shared.currentCanvasID.uuidString,
            canvasGeometry: checkpoint.canvasGeometry ?? AnnotationOverlayController.shared.currentCanvasDescriptor.geometry
        ) {
            qid = item.id
            _ = taskQueue.markRunning(id: item.id)
        }
        currentQueuedTaskID = qid
        if let qid {
            _ = taskQueue.updateProgress(id: qid, steps: checkpoint.step, checkpointID: checkpoint.id, summary: "")
        }
        persistQueueLocked()
        return qid
    }

    private func updateQueueProgress(_ qid: UUID?, steps: Int? = nil, checkpointID: String? = nil, summary: String? = nil) {
        guard let qid else { return }
        queueLock.lock()
        _ = taskQueue.updateProgress(id: qid, steps: steps, checkpointID: checkpointID, summary: summary)
        persistQueueLocked()
        queueLock.unlock()
        refreshQueueUI()
    }

    private func failQueuedTaskStart(_ qid: UUID?, reason: String) {
        guard let qid else { return }
        queueLock.lock()
        _ = taskQueue.finish(id: qid, status: .failed, summary: reason, error: reason)
        if currentQueuedTaskID == qid { currentQueuedTaskID = nil }
        persistQueueLocked()
        queueLock.unlock()
        refreshQueueUI()
    }

    private func takePendingActivation() -> UUID? {
        queueLock.lock()
        defer { queueLock.unlock() }
        let id = pendingActivationTaskID
        pendingActivationTaskID = nil
        return id
    }

    private func consumePendingDismiss(for qid: UUID?) -> Bool {
        queueLock.lock()
        defer { queueLock.unlock() }
        guard let pending = pendingDismissTaskID else { return false }
        if qid == nil || pending == qid {
            pendingDismissTaskID = nil
            return true
        }
        return false
    }

    private func startQueuedTask(id: UUID) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.startQueuedTask(id: id) }
            return
        }
        guard !running else { return }
        guard let queued = queueSnapshot().task(id: id) else { return }
        guard !queued.isTerminal else { return }
        showPanel()
        restoreTaskCanvas(id: queued.canvasID, geometry: queued.canvasGeometry)
        var resume: TaskCheckpoint?
        if let cpID = queued.checkpointID, let cp = checkpointStore.load(id: cpID), cp.isRecoverable {
            resume = checkpointStore.prepareResume(id: cp.id) ?? cp
        } else if let wsID = queued.workspaceTaskID, let cp = checkpointStore.load(forTaskID: wsID), cp.isRecoverable {
            resume = checkpointStore.prepareResume(id: cp.id) ?? cp
        }
        workspace.appendAudit(kind: "queue", message: "开始队列任务：\(queued.title)（\(resume != nil ? "从断点继续" : "新开始")）")
        if let resume {
            startTask(prompt: queued.prompt, dryRun: queued.dryRun, resumeFrom: resume, queueTaskID: id)
        } else {
            startTask(prompt: queued.prompt, dryRun: queued.dryRun, queueTaskID: id)
        }
    }

    private func startNextQueuedIfNeeded() {
        guard !running else { return }
        queueLock.lock()
        guard let next = taskQueue.startNext() else {
            queueLock.unlock()
            return
        }
        persistQueueLocked()
        queueLock.unlock()
        workspace.appendAudit(kind: "queue", message: "自动开始下一条排队任务：\(next.title)")
        startQueuedTask(id: next.id)
    }

    private func finalizeQueueRun(qid: UUID?, taskStatus: String, endReason: String, finalMessage: String, checkpoint: TaskCheckpoint?, switched: Bool, dismissed: Bool) {
        guard let qid else { return }
        queueLock.lock()
        if let checkpoint {
            _ = taskQueue.updateProgress(id: qid, steps: checkpoint.step, checkpointID: checkpoint.id, summary: finalMessage.isEmpty ? endReason : finalMessage)
        }
        if !switched && !dismissed {
            let summary = finalMessage.isEmpty ? endReason : finalMessage
            switch taskStatus {
            case TaskCheckpoint.statusCompleted:
                _ = taskQueue.finish(id: qid, status: .completed, summary: summary)
            case TaskCheckpoint.statusFailed:
                _ = taskQueue.finish(id: qid, status: .failed, summary: summary, error: summary)
            case TaskCheckpoint.statusBlocked:
                _ = taskQueue.finish(id: qid, status: .blocked, summary: summary, error: summary)
            case "cancelled":
                _ = taskQueue.finish(id: qid, status: .cancelled, summary: summary)
            default:
                _ = taskQueue.finish(id: qid, status: .stopped, summary: summary)
            }
        }
        if currentQueuedTaskID == qid { currentQueuedTaskID = nil }
        persistQueueLocked()
        queueLock.unlock()
        refreshQueueUI()
    }

    /// 本地等价事件桥：attachmentRequest/chunk/unavailable、historyRequest、tool.call 走本地 SQLite，不接官方服务。
    @discardableResult
    func handleLocalOfficialEvent(_ event: OfficialAppEvent) -> [LocalOutboundEvent] {
        guard let responder = localEventResponder else { return [] }
        let outputs = responder.handle(event)
        for output in outputs {
            let line = "本地等价事件 \(output.wireType)（非官方服务）：\(output.payloadJSON.prefix(220))"
            workspace.appendAudit(kind: "local-event", message: line)
            localStore?.saveAudit(kind: "local-event", message: line)
        }
        refreshQueueUI()
        return outputs
    }

    /// 任务结束时把可见回答以分块附件存入本地 SQLite，并走 attachmentRequest→chunk 本地等价路径（非官方历史服务）。
    private func persistReplyAttachmentIfNeeded(finalMessage: String, taskID: UUID) {
        guard !finalMessage.isEmpty, let responder = localEventResponder else { return }
        let data = Data(finalMessage.prefix(262_144).utf8)
        let name = "task-\(taskID.uuidString)-reply.txt"
        guard let attachment = try? responder.store.storeAttachment(name: name, data: data, chunkSize: 4096) else { return }
        workspace.appendAudit(kind: "local-event", message: "本地附件等价：回复已分块存入 SQLite（\(attachment.chunkCount) 块，\(attachment.totalBytes) 字节；本地编码 base64）")
        let request = OfficialHistoryAttachmentRequest(
            transferID: "local-reply-\(taskID.uuidString)",
            attachmentID: attachment.id,
            updateID: nil
        )
        _ = handleLocalOfficialEvent(.attachmentRequest(request))
    }

    private func safeHistorySummary(_ raw: String, maxChars: Int = 240) -> String {
        let single = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !single.isEmpty else { return "" }
        return single.count > maxChars ? String(single.prefix(maxChars)) + "…" : single
    }

    /// 运行时把 task/checkpoint 与本地历史 session 关联，并写入开始/恢复的安全摘要（不存截图/敏感输入/原始命令）。
    @discardableResult
    private func prepareRuntimeHistorySession(taskID: UUID, checkpointID: String, prompt: String, status: String, resumed: Bool) -> String {
        let fallback = "task:\(taskID.uuidString)"
        guard let store = localStore else { return fallback }
        let sessionID = store.historySessionID(forTaskID: taskID) ?? fallback
        try? store.upsertHistorySession(
            id: sessionID,
            title: safeHistorySummary(prompt, maxChars: 80),
            metadata: ["source": "runtime", "local_equivalent": "true"],
            updatedAt: Date()
        )
        try? store.bindHistorySession(sessionID: sessionID, taskID: taskID, checkpointID: checkpointID, status: status)
        try? store.appendHistoryEntry(
            sessionID: sessionID,
            role: "user",
            kind: resumed ? "task_resume" : "task_start",
            text: (resumed ? "恢复任务：" : "开始任务：") + safeHistorySummary(prompt, maxChars: 200),
            metadata: ["task_id": taskID.uuidString, "checkpoint_id": checkpointID, "status": status]
        )
        return sessionID
    }

    private func recordRuntimeHistory(
        sessionID: String,
        taskID: UUID,
        checkpointID: String?,
        role: String,
        kind: String,
        text: String,
        metadata: [String: String] = [:]
    ) {
        guard let store = localStore else { return }
        var merged = metadata
        merged["task_id"] = taskID.uuidString
        if let checkpointID { merged["checkpoint_id"] = checkpointID }
        try? store.appendHistoryEntry(sessionID: sessionID, role: role, kind: kind, text: text, metadata: merged)
    }

    private func recordLocalTelemetry(_ sample: LocalTelemetrySample) {
        telemetryRecorder.record(sample)
        lastLocalTelemetry = sample
        workspace.appendAudit(kind: "telemetry", message: sample.summaryLine)
        localStore?.saveAudit(kind: "local-telemetry", message: sample.summaryLine)
        DispatchQueue.main.async { [weak self] in
            self?.auxiliaries.refreshQueue()
        }
    }

    // MARK: - TaskQueueActionHandling（activate / dismiss 本地队列等价）

    func activateTask(id raw: String) -> TaskQueueActionResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        queueLock.lock()
        guard let id = taskQueue.resolveID(trimmed) else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "未找到队列任务：\(trimmed)")
        }
        guard let target = taskQueue.task(id: id) else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "未找到队列任务：\(trimmed)")
        }
        guard !target.isTerminal else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "任务已结束/已关闭，不能激活：\(target.title)")
        }
        if running, currentQueuedTaskID == id {
            queueLock.unlock()
            return TaskQueueActionResult(ok: true, message: "任务已在运行：\(target.title)", task: target)
        }
        let hasCurrentRun = running && currentQueuedTaskID != nil
        guard let activated = taskQueue.activate(id: id) else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "无法激活任务：\(target.title)")
        }
        if hasCurrentRun {
            pendingActivationTaskID = activated.id
        }
        persistQueueLocked()
        queueLock.unlock()
        restoreTaskCanvas(id: activated.canvasID, geometry: activated.canvasGeometry)
        let line: String
        if hasCurrentRun {
            line = "切换任务：先暂停当前任务并保留断点，随后启动「\(activated.title)」"
            workspace.appendAudit(kind: "queue", message: line)
            localStore?.saveAudit(kind: "queue", message: line)
            releaseTaskInputsForSwitch(reason: "切换任务")
            // 停止当前任务循环；收尾主线程再启动目标任务，保证不会两个任务同时抢键鼠。
            requestTaskStop(source: .queueSwitch)
        } else {
            line = "激活队列任务「\(activated.title)」（安全单执行）"
            workspace.appendAudit(kind: "queue", message: line)
            localStore?.saveAudit(kind: "queue", message: line)
            DispatchQueue.main.async { [weak self] in self?.startQueuedTask(id: activated.id) }
        }
        refreshQueueUI()
        return TaskQueueActionResult(ok: true, message: line, task: activated)
    }

    func dismissTask(id raw: String) -> TaskQueueActionResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        queueLock.lock()
        guard let id = taskQueue.resolveID(trimmed) else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "未找到队列任务：\(trimmed)")
        }
        guard let target = taskQueue.task(id: id) else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "未找到队列任务：\(trimmed)")
        }
        let isCurrentRun = running && currentQueuedTaskID == id
        guard let dismissed = taskQueue.dismiss(id: id) else {
            queueLock.unlock()
            return TaskQueueActionResult(ok: false, message: "无法关闭任务：\(target.title)")
        }
        if isCurrentRun { pendingDismissTaskID = id }
        persistQueueLocked()
        queueLock.unlock()
        let line = isCurrentRun
            ? "关闭当前任务「\(target.title)」：已请求停止并标记取消"
            : "关闭队列任务「\(target.title)」：状态 -> \(dismissed.status.rawValue)"
        workspace.appendAudit(kind: "queue", message: line)
        localStore?.saveAudit(kind: "queue", message: line)
        if isCurrentRun {
            releaseTaskInputsForSwitch(reason: "关闭当前任务")
            requestTaskStop(source: .queueDismiss)
        }
        refreshQueueUI()
        return TaskQueueActionResult(ok: true, message: line, task: dismissed)
    }

    /// 任务切换/关闭前释放可能按住的键鼠并取消确认。
    private func releaseTaskInputsForSwitch(reason: String) {
        activeTaskScope?.confirmationBroker.cancelAll(reason: reason)
        activeTaskScope?.actionQueue.discardPending()
        _ = activeTaskScope?.releaseAllHeldInputs()
        finishConfirmation(.cancel(reason))
    }

    private func loadRecoveryCheckpoint() {
        guard let cp = checkpointStore.load(), !cp.prompt.isEmpty else {
            recoveryCheckpoint = nil
            return
        }
        // WorkspaceStore 加载时已把遗留 running 任务/检查点标记为 interrupted。
        var interrupted = cp
        if interrupted.status == TaskCheckpoint.statusRunning {
            interrupted.status = TaskCheckpoint.statusInterrupted
            interrupted.updatedAt = Date()
            checkpointStore.save(interrupted)
        }
        recoveryCheckpoint = interrupted
        restoreTaskCanvas(id: interrupted.canvasID, geometry: interrupted.canvasGeometry)
        setComposerText(interrupted.prompt)
        updateComposerHeight()
        setStatus("Ready", color: .systemOrange, hint: interrupted.resumeSummary)
    }

    private func resumeInterruptedTask() {
        guard !running else { return }
        guard let cp = recoveryCheckpoint ?? checkpointStore.load() else { return }
        showPanel()
        setComposerText(cp.prompt)
        resumeTaskFromCheckpoint(cp)
    }

    private func resumeTaskFromCheckpoint(_ cp: TaskCheckpoint) {
        guard !running else { return }
        cancelWaitingUserAutoResume()
        restoreTaskCanvas(id: cp.canvasID, geometry: cp.canvasGeometry)
        let waitReason = cp.waitingForUserReason
        let wasWaitingForUser = cp.isWaitingForUser
        guard let preparedBase = checkpointStore.prepareResume(id: cp.id) else {
            setStatus("Ready", color: .systemOrange, hint: "该断点不可恢复（可能已完成）")
            recoveryCheckpoint = nil
            return
        }
        let prepared: TaskCheckpoint
        if wasWaitingForUser {
            prepared = TaskUserWaitRecovery.attachResumeContext(
                to: preparedBase,
                userText: nil,
                screenChanged: false,
                waitingReason: waitReason
            )
            checkpointStore.save(prepared)
        } else {
            prepared = preparedBase
        }
        recoveryCheckpoint = prepared
        setComposerText(prepared.prompt)
        startTask(prompt: prepared.prompt, dryRun: prepared.dryRun, resumeFrom: prepared)
    }

    /// 当前是否存在等待用户处理的断点（优先当前恢复卡片，其次最新恢复断点）。
    private func pendingWaitingUserCheckpoint() -> TaskCheckpoint? {
        if let cp = recoveryCheckpoint, cp.isWaitingForUser { return cp }
        if let cp = checkpointStore.load(), cp.isWaitingForUser { return cp }
        return nil
    }

    /// 从“等待用户处理”状态恢复原任务：保留原 prompt、进度与上下文，不把“继续”当成新任务。
    private func resumeWaitingUserTask(checkpointID: String, userText: String?, screenChanged: Bool) {
        guard !running else { return }
        guard let waiting = checkpointStore.load(id: checkpointID) ?? recoveryCheckpoint, waiting.isWaitingForUser else { return }
        let waitReason = waiting.waitingForUserReason
        cancelWaitingUserAutoResume()
        guard let preparedBase = checkpointStore.prepareResume(id: waiting.id) else {
            recoveryCheckpoint = nil
            return
        }
        let prepared = TaskUserWaitRecovery.attachResumeContext(
            to: preparedBase,
            userText: userText,
            screenChanged: screenChanged,
            waitingReason: waitReason
        )
        checkpointStore.save(prepared)
        recoveryCheckpoint = prepared
        let source = screenChanged ? "屏幕变化" : (userText != nil ? "用户继续" : "手动恢复")
        workspace.appendAudit(kind: "task", message: "从等待用户处理恢复原任务（\(source)）：\(prepared.prompt)")
        if userText == nil && !screenChanged {
            showPanel()
            setComposerText(prepared.prompt)
        } else {
            setComposerText("")
        }
        startTask(
            prompt: prepared.prompt,
            dryRun: prepared.dryRun,
            resumeFrom: prepared,
            origin: prepared.speechOrigin
        )
    }

    /// 等待用户处理期间监控屏幕明显变化（如登录页消失/游戏进入），变化后自动恢复原任务。
    private func startWaitingUserAutoResume(checkpointID: String, baseline: FrameFingerprint, request: DisplaySelectionRequest?) {
        cancelWaitingUserAutoResume()
        let token = UUID()
        waitingUserResumeToken = token
        let pollNanoseconds: UInt64 = 2_000_000_000
        let maxPolls = 300
        waitingUserResumeTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            for _ in 0..<maxPolls {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: pollNanoseconds)
                if Task.isCancelled { return }
                let active = DispatchQueue.main.sync {
                    self.waitingUserResumeToken == token && !self.running
                }
                if !active { return }
                guard let captured = try? await ScreenCaptureService.captureJPEG(
                    maxLongEdge: 1280,
                    jpegQuality: 0.65,
                    requestPermissionIfNeeded: false,
                    request: request
                ) else { continue }
                if TaskUserWaitRecovery.shouldAutoResume(baseline: baseline, current: captured.fingerprint) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.running, self.waitingUserResumeToken == token else { return }
                        self.resumeWaitingUserTask(checkpointID: checkpointID, userText: nil, screenChanged: true)
                    }
                    return
                }
            }
        }
    }

    private func cancelWaitingUserAutoResume() {
        waitingUserResumeToken = nil
        waitingUserResumeTask?.cancel()
        waitingUserResumeTask = nil
    }

    private func resumeTaskFromHistory(taskID: UUID) {
        guard !running else { return }
        guard let cp = checkpointStore.load(forTaskID: taskID) ?? checkpointStore.load() else { return }
        showPanel()
        resumeTaskFromCheckpoint(cp)
    }

    private func currentSpeechOrigin() -> SpeechTaskOrigin {
        steeringLock.lock()
        defer { steeringLock.unlock() }
        return currentTaskOrigin
    }

    private func setCurrentSpeechOrigin(_ origin: SpeechTaskOrigin) {
        steeringLock.lock()
        currentTaskOrigin = origin
        steeringLock.unlock()
    }

    private func markCurrentTaskVoiceOrigin() {
        steeringLock.lock()
        currentTaskOrigin = .voice
        steeringLock.unlock()
    }

    private func peekPendingSteeringItems() -> [PendingSteeringItem] {
        steeringQueue.snapshot()
    }

    private func takePendingSteeringItems() -> [PendingSteeringItem] {
        steeringQueue.takeAll()
    }

    private func syncPendingSteering(into checkpoint: inout TaskCheckpoint) {
        let items = steeringQueue.snapshot()
        checkpoint.pendingSteeringItems = items
        checkpoint.pendingSteering = items.last?.text
    }

    /// 运行中补充输入（打字/语音走同一条 FIFO steering 队列，下一轮模型请求前按顺序注入并写入会话历史）。
    private func queueSteering(_ task: String, source: String) {
        let trimmed = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = steeringQueue.enqueue(text: trimmed, source: source) else { return }
        if source == "voice" {
            markCurrentTaskVoiceOrigin()
        }
        if let taskID = currentTaskID, var cp = checkpointStore.load(forTaskID: taskID) {
            syncPendingSteering(into: &cp)
            if source == "voice" { cp.taskOrigin = SpeechTaskOrigin.voice.rawValue }
            cp.updatedAt = Date()
            checkpointStore.save(cp)
        }
        physicalInputAutoPaused = false
        if pauseController.isPaused { resumeTask() }
        let ts = SteeringInjection.timestamp(item.queuedAt)
        setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "已加入下一步队列：\(trimmed)")
        workspace.appendAudit(kind: source == "voice" ? "voice" : "steering", message: "\(source == "voice" ? "语音" : "文字")补充指令 @ \(ts)：\(trimmed)")
    }

    // MARK: - 设置同步

    func applySettings() {
        settings = settingsStore.settings
        dryRun = settings.dryRunByDefault
        speechOutput.updateConfiguration(settings.speechOutputConfig)
        UIHelpers.runOnMain {
            self.speedControl?.speed = self.settings.modelSpeed
            self.reasoningControl?.reasoning = self.settings.reasoningEffort
            self.updateSendButtonState()
            self.styleDryRunButton()
            if let controller = self.voiceController, !self.isVoiceSessionActive {
                controller.cancel()
                self.speechOutput.setListening(false)
                self.voiceController = nil
            }
            self.updateVoiceIdleLabel()
            self.positionPanel()
            self.refreshHotKeys()
            self.auxiliaries.applySettingsToWindows()
        }
    }

    @objc private func cycleSpeed() {
        let next = settings.modelSpeed.next
        let saved = settingsStore.update { $0.modelSpeed = next }
        settings = saved
        speedControl.speed = saved.modelSpeed
        workspace.appendAudit(kind: "settings", message: "模型速度 -> \(saved.modelSpeed.displayName)")
        let hint = saved.modelSpeed.composerHint
        statusHint.stringValue = hint
        statusHint.toolTip = hint
    }

    @objc private func cycleReasoning() {
        let next = settings.reasoningEffort.next
        settingsStore.update { $0.reasoningEffort = next }
        settings = settingsStore.settings
        reasoningControl.reasoning = next
        workspace.appendAudit(kind: "settings", message: "推理档位 -> \(next.chineseShortName)")
        let hint = next.switchStatusHint
        statusHint.stringValue = hint
        statusHint.toolTip = hint
        enforceComposerSize()
    }

    // MARK: - UI 动作

    @objc private func micClicked() { toggleVoice() }
    @objc private func sendClicked() {
        let trimmed = ComposerInputRules.trimmed(composerText)
        if running && (trimmed.isEmpty || !settings.typeToSkydiveWhileRunning) {
            stopCurrentTask(source: .sendButton)
            return
        }
        startTaskFromUI()
    }
    @objc private func toggleDryRun() {
        dryRun.toggle()
        styleDryRunButton()
    }
    @objc private func openLauncher() { auxiliaries.showLauncher() }
    @objc private func openHistory() { auxiliaries.showHistory() }
    @objc private func openNotes() { auxiliaries.showNotes() }
    @objc private func openSettings() { auxiliaries.showSettings() }
    @objc private func openPermissions() { auxiliaries.showPermissions() }
    @objc private func dismissPanelAction() { hidePanel() }

    private func newTaskFromUI() {
        showPanel()
        if running {
            focusComposerInput()
            if settings.typeToSkydiveWhileRunning {
                setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "任务运行中：输入将作为补充指令，Return 发送")
            } else {
                setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "已有任务正在运行。")
            }
            return
        }
        draftedVoiceText = nil
        setComposerText("")
        clearStoredDraft()
        replyText = ""
        replyIsError = false
        currentTaskPrompt = ""
        focusComposerInput()
        setStatus("Ready", color: UITheme.accentCyan, hint: ComposerStatusPresentation.idlePlaceholder)
    }

    @objc private func pauseClicked() {
        if pauseController.isPaused {
            resumeTask()
        } else {
            pauseTask()
        }
    }

    @objc private func stopClicked() {
        stopCurrentTask(source: .button)
    }

    func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView, textView === inputTextView else { return }
        if !composerText.isEmpty { resetInputStatusIfIdle() }
        updateComposerChrome()
        if !suppressDraftSave {
            scheduleDraftSave()
        }
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            handleComposerEscape()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let event = NSApp.currentEvent
            let keyCode = UInt32(event?.keyCode ?? UInt16(ComposerInputRules.returnKeyCode))
            let flags = event?.modifierFlags ?? []
            let hasMarked = textView.hasMarkedText()
            let shouldSend = ComposerInputRules.shouldSendOnReturn(
                keyCode: keyCode,
                hasMarkedText: hasMarked,
                shiftPressed: flags.contains(.shift),
                commandPressed: flags.contains(.command),
                optionPressed: flags.contains(.option),
                controlPressed: flags.contains(.control)
            )
            if shouldSend {
                startTaskFromUI()
                return true
            }
            if hasMarked {
                // 输入法组合态：Enter 交给输入法确认候选，不发送。
                return false
            }
            if flags.contains(.shift) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return false
        }
        return false
    }

    private func startTaskFromUI() {
        let task = ComposerInputRules.trimmed(composerText)
        let intent = ComposerInputRules.sendIntent(
            text: composerText,
            isRunning: running,
            typeToSkydiveWhileRunning: settings.typeToSkydiveWhileRunning
        )
        switch intent {
        case .blockedEmpty:
            setStatus("Ready", color: UITheme.accentCyan, hint: ComposerStatusPresentation.idlePlaceholder)
            return
        case .blockedRunning:
            if let queued = enqueuePrompt(task, dryRun: dryRun) {
                setComposerText("")
                clearStoredDraft()
                setStatus("Queued", color: UITheme.accentBlue, hint: "已加入本地队列：\(queued.title)（同一时间只运行 1 个任务）")
            } else {
                setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "已有任务正在运行。")
            }
            return
        case .steer:
            draftedVoiceText = nil
            setComposerText("")
            queueSteering(task, source: "typed")
            return
        case .send:
            if settings.keepFocusInSkydive {
                UIHelpers.runOnMain { [weak self] in
                    guard let self else { return }
                    self.showPanel()
                    NSApp.activate(ignoringOtherApps: true)
                    self.panel.makeKeyAndOrderFront(nil)
                    self.focusComposerInput()
                }
            }
            let origin: SpeechTaskOrigin = (draftedVoiceText != nil && draftedVoiceText == task) ? .voice : .text
            draftedVoiceText = nil
            startTask(prompt: task, dryRun: dryRun, origin: origin)
        }
    }

    // MARK: - 语音

    private func ensureVoiceController() -> VoiceInputController {
        if let voiceController { return voiceController }
        let controller = VoiceInputController(environment: voiceEnvironment(), settings: settingsStore.settings)
        controller.onNotice = { [weak self] message in
            UIHelpers.runOnMain {
                self?.setStatus("Mic changed", color: .systemOrange, hint: message)
                self?.workspace.appendAudit(kind: "voice", message: message)
            }
        }
        controller.onPartial = { [weak self] text in
            UIHelpers.runOnMain {
                guard let self else { return }
                self.setComposerText(text)
                self.setStatus("Speak to Skydive RE", color: UITheme.accentCyan, spinning: true, hint: text)
            }
        }
        controller.onFinal = { [weak self] text in
            UIHelpers.runOnMain {
                guard let self else { return }
                self.voiceBusy = false
                self.voiceIsListening = false
                self.voicePTTActive = false
                self.voiceGraceUntil = nil
                self.waveform.active = false
                self.updateMicButton(listening: false)
                self.speechOutput.setListening(false)
                NSSound(named: "Pop")?.play()
                self.updateVoiceIdleLabel()
                let route = VoiceSteeringRouter.route(
                    text: text,
                    isRunning: self.running,
                    autoSendVoice: self.settings.autoSendVoice
                )
                switch route {
                case .ignoreEmpty:
                    self.setStatus("Ready", color: UITheme.accentCyan, hint: "未检测到语音")
                case .startTask:
                    self.setComposerText(text)
                    self.setStatus("Ready", color: UITheme.accentCyan, hint: "对话已结束")
                    self.draftedVoiceText = nil
                    self.startTask(prompt: text, dryRun: self.dryRun, origin: .voice)
                case .steerRunningTask:
                    self.setComposerText("")
                    self.draftedVoiceText = nil
                    self.queueSteering(text, source: "voice")
                case .draftOnly:
                    self.setComposerText(text)
                    self.draftedVoiceText = text
                    if self.running {
                        self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "按 Return 键向运行中的任务补充指令")
                    } else {
                        self.scheduleDraftSave()
                        self.setStatus("Ready", color: UITheme.accentCyan, hint: "对话已结束")
                    }
                }
            }
        }
        controller.onError = { [weak self] message in
            UIHelpers.runOnMain {
                guard let self else { return }
                self.voiceBusy = false
                self.voiceIsListening = false
                self.voicePTTActive = false
                self.voiceGraceUntil = nil
                self.waveform.active = false
                self.updateMicButton(listening: false)
                self.speechOutput.setListening(false)
                let status = message.contains("未配置语音识别") ? "Voice not configured" : "Voice unavailable"
                self.setStatus(status, color: .systemOrange, hint: message)
                self.workspace.appendAudit(kind: "voice", message: "语音不可用：\(message)")
                self.updateVoiceIdleLabel(ready: false)
            }
        }
        controller.onStateChange = { [weak self] state in
            UIHelpers.runOnMain {
                guard let self else { return }
                switch state {
                case .idle:
                    self.voiceIsListening = false
                    self.waveform.active = false
                    self.updateMicButton(listening: false)
                    self.voiceGraceUntil = nil
                    self.speechOutput.setListening(false)
                    if !self.running {
                        self.setStatus("Ready", color: UITheme.accentCyan, hint: ComposerStatusPresentation.idlePlaceholder)
                    }
                case .listening:
                    self.voiceIsListening = true
                    self.voiceGraceUntil = Date().addingTimeInterval(2.5)
                    self.waveform.active = true
                    self.updateMicButton(listening: true)
                    self.speechOutput.setListening(true)
                    if self.running {
                        self.setStatus("Speak to Skydive RE", color: UITheme.accentCyan, spinning: true, hint: "说话以向运行中的任务补充指令")
                    } else {
                        self.setStatus("Speak to Skydive RE", color: UITheme.accentCyan, spinning: true, hint: ComposerStatusPresentation.idlePlaceholder)
                    }
                case .processing:
                    self.voiceIsListening = false
                    self.waveform.active = false
                    self.updateMicButton(listening: false)
                    self.setStatus("Starting voice", color: UITheme.accentBlue, spinning: true, hint: "流式语音识别")
                case .unavailable:
                    self.voiceIsListening = false
                    self.voiceGraceUntil = nil
                    self.waveform.active = false
                    self.updateMicButton(listening: false)
                    self.speechOutput.setListening(false)
                case .failed(let message):
                    self.voiceIsListening = false
                    self.voiceGraceUntil = nil
                    self.waveform.active = false
                    self.updateMicButton(listening: false)
                    self.speechOutput.setListening(false)
                    let status = message.contains("未配置语音识别") ? "Voice not configured" : "Voice unavailable"
                    self.setStatus(status, color: .systemOrange, hint: message)
                    self.updateVoiceIdleLabel(ready: false)
                }
            }
        }
        controller.onLevel = { [weak self] level in
            DispatchQueue.main.async {
                self?.waveform.setLevel(level)
            }
        }
        voiceController = controller
        updateVoiceIdleLabel()
        return controller
    }

    private func updateMicButton(listening: Bool) {
        micButton.layer?.backgroundColor = NSColor.clear.cgColor
        micButton.contentTintColor = listening ? UITheme.accentCyan : .labelColor
        micButton.image = UITheme.symbol(listening ? "waveform" : "mic", size: 16, weight: .medium)
        micButton.toolTip = listening ? "取消语音连接" : ComposerStatusPresentation.idlePlaceholder
        micButton.setAccessibilityLabel(listening ? "取消语音连接" : "语音输入")
    }

    func toggleVoice() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let controller = self.ensureVoiceController()
            if self.voiceBusy {
                if controller.isListening {
                    controller.stop()
                } else {
                    controller.cancel()
                    self.voiceBusy = false
                    self.voiceIsListening = false
                    self.voicePTTActive = false
                    self.voiceGraceUntil = nil
                    self.waveform.active = false
                    self.updateMicButton(listening: false)
                    self.speechOutput.setListening(false)
                    self.setStatus("Ready", color: UITheme.accentCyan, hint: "就绪")
                }
                return
            }
            self.beginVoiceListening(controller: controller, maxDuration: 30, fromPTT: false)
        }
    }

    /// 全局按住 Ctrl+Shift 按下：开始录音（与麦克风按钮共用同一语音链路）。
    private func startVoiceFromPTT() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.voiceBusy else { return }
            let controller = self.ensureVoiceController()
            self.beginVoiceListening(controller: controller, maxDuration: 60, fromPTT: true)
        }
    }

    /// 全局按住 Ctrl+Shift 松开任意一个键：立即结束录音并提交 final。
    private func finishVoiceFromPTT() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.voicePTTActive else { return }
            self.voicePTTActive = false
            self.workspace.appendAudit(kind: "voice", message: "Ctrl + Shift 松开：结束语音")
                self.voiceGraceUntil = Date().addingTimeInterval(1.0)
                if let controller = self.voiceController, controller.isListening {
                    controller.stop()
                } else if let controller = self.voiceController, self.voiceBusy {
                    controller.cancel()
                    self.voiceBusy = false
                    self.voiceIsListening = false
                    self.waveform.active = false
                    self.updateMicButton(listening: false)
                    self.speechOutput.setListening(false)
                    self.setStatus("Ready", color: UITheme.accentCyan, hint: "就绪")
                }
        }
    }

    private func beginVoiceListening(controller: VoiceInputController, maxDuration: TimeInterval, fromPTT: Bool) {
        let readiness = controller.readiness
        switch readiness {
        case .notConfigured:
            if fromPTT {
                workspace.appendAudit(kind: "voice", message: "Ctrl + Shift 按下：无法开始语音（\(readiness.message)）")
            }
            setStatus("Voice not configured", color: .systemOrange, hint: readiness.message)
            workspace.appendAudit(kind: "voice", message: "未配置语音识别（ASR）：\(readiness.message)")
            updateVoiceIdleLabel()
            return
        case .micDenied, .configInvalid, .unavailable:
            if fromPTT {
                workspace.appendAudit(kind: "voice", message: "Ctrl + Shift 按下：无法开始语音（\(readiness.message)）")
            }
            setStatus("Voice unavailable", color: .systemOrange, hint: readiness.message)
            workspace.appendAudit(kind: "voice", message: "语音不可用：\(readiness.message)")
            updateVoiceIdleLabel()
            return
        case .needsMicPermission, .ready:
            break
        }
        if running {
            // 运行中语音不再停掉任务：final 后走 steering 队列注入当前任务。
            // 旧版自动暂停状态清理（新默认物理输入接管不再设置该标记），避免残留状态干扰语音。
            if pauseController.isPaused && physicalInputAutoPaused {
                resumeTask()
                physicalInputAutoPaused = false
            }
        }
        voiceBusy = true
        voicePTTActive = fromPTT
        // barge-in：开始说话立即停止当前 TTS，并在监听/识别期间抑制播报（防回声/自听）。
        speechOutput.setListening(true)
        if fromPTT {
            workspace.appendAudit(kind: "voice", message: "Ctrl + Shift 按下：开始语音")
        }
        voiceGraceUntil = Date().addingTimeInterval(2.5)
        NSSound(named: "Tink")?.play()
        updateMicButton(listening: true)
        if running {
            setStatus("Speak to Skydive RE", color: UITheme.accentCyan, spinning: true, hint: "说话以向运行中的任务补充指令")
        } else {
            setStatus("Speak to Skydive RE", color: UITheme.accentCyan, spinning: true, hint: ComposerStatusPresentation.idlePlaceholder)
        }
        controller.start(maxDuration: maxDuration)
    }

    // MARK: - 任务执行

    /// 停止审计只记录来源枚举名（脱敏，不含快捷键/配置/任务文本）。
    private func appendStopAudit(_ line: String) {
        workspace.appendAudit(kind: "stop", message: line)
        localStore?.saveAudit(kind: "stop", message: line)
    }

    /// 请求停止并记录首次来源；返回 true 表示本次调用新触发停止。
    @discardableResult
    private func requestTaskStop(source: StopController.StopSource) -> Bool {
        let isNew = stopController.requestStop(source: source)
        if isNew {
            appendStopAudit("停止请求 source=\(source.rawValue)")
        }
        return isNew
    }

    private func stopCurrentTask(source: StopController.StopSource) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cancelWaitingUserAutoResume()
            self.speechOutput.stop(reason: "task_stop")
            let isNew = self.stopController.requestStop(source: source)
            if isNew && self.running {
                self.appendStopAudit("停止请求 source=\(source.rawValue)")
            }
            self.pauseController.requestStop()
            self.activeTaskScope?.confirmationBroker.cancelAll(reason: "用户停止")
            self.activeTaskScope?.actionQueue.discardPending()
            _ = self.activeTaskScope?.releaseAllHeldInputs()
            self.finishConfirmation(.cancel("用户停止"))
            if self.running {
                self.setStatus("Stopping…", color: .systemOrange, hint: "正在停止…")
            }
        }
    }

    private func pauseTask() {
        guard running else { return }
        pauseController.pause()
        if let taskID = currentTaskID, var cp = checkpointStore.load(forTaskID: taskID) {
            cp.wasPaused = true
            cp.status = TaskCheckpoint.statusPaused
            syncPendingSteering(into: &cp)
            cp.updatedAt = Date()
            checkpointStore.save(cp)
            workspace.updateTask(id: taskID) { $0.status = TaskCheckpoint.statusPaused }
        }
        queueLock.lock()
        if let qid = currentQueuedTaskID {
            _ = taskQueue.pause(id: qid, reason: "已暂停（保留断点）")
            persistQueueLocked()
        }
        queueLock.unlock()
        refreshQueueUI()
        UIHelpers.runOnMain {
            self.stylePauseButton()
            self.setStatus("Paused", color: .systemOrange, hint: "点击「继续」以恢复。")
        }
    }

    private func resumeTask() {
        guard running else { return }
        physicalInputAutoPaused = false
        physicalInputGraceUntil = Date().addingTimeInterval(1.5)
        pauseController.resume()
        if let taskID = currentTaskID, var cp = checkpointStore.load(forTaskID: taskID) {
            cp.wasPaused = false
            cp.status = TaskCheckpoint.statusRunning
            cp.updatedAt = Date()
            checkpointStore.save(cp)
            workspace.updateTask(id: taskID) { $0.status = "running" }
        }
        queueLock.lock()
        if let qid = currentQueuedTaskID {
            _ = taskQueue.resume(id: qid)
            persistQueueLocked()
        }
        queueLock.unlock()
        refreshQueueUI()
        UIHelpers.runOnMain {
            self.stylePauseButton()
            self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "运行中")
        }
    }

    private func startTask(prompt: String, dryRun: Bool, resumeFrom: TaskCheckpoint? = nil, origin: SpeechTaskOrigin = .text, queueTaskID: UUID? = nil) {
        // 等待用户处理时用户发送“继续/好了/已登录/进游戏了”等：恢复原任务与原断点，不新建“继续”任务。
        if resumeFrom == nil, !running,
           let waiting = pendingWaitingUserCheckpoint(),
           TaskUserWaitRecovery.isContinueIntent(prompt) {
            resumeWaitingUserTask(checkpointID: waiting.id, userText: prompt, screenChanged: false)
            return
        }
        cancelWaitingUserAutoResume()
        if let cp = resumeFrom, cp.canvasID != nil {
            restoreTaskCanvas(id: cp.canvasID, geometry: cp.canvasGeometry)
        }
        // 正在运行且不是从队列调度来的普通新任务：安全单执行，改为加入本地队列而不是并发抢键鼠。
        if running && resumeFrom == nil && queueTaskID == nil {
            if let queued = enqueuePrompt(prompt, dryRun: dryRun) {
                DispatchQueue.main.async { [weak self] in
                    self?.setComposerText("")
                    self?.clearStoredDraft()
                    self?.setStatus("Queued", color: UITheme.accentBlue, hint: "已加入本地队列：\(queued.title)（同一时间只运行 1 个任务）")
                }
            }
            return
        }
        let config: AppConfig
        do {
            // 每次任务启动都读取最新设置（含设置窗口保存的模型配置），保存后无需重启即生效。
            config = try AppConfig.load(settings: settingsStore.settings)
        } catch {
            failQueuedTaskStart(queueTaskID, reason: error.localizedDescription)
            setStatus("Connection error", color: .systemRed, hint: error.localizedDescription)
            workspace.appendAudit(kind: "error", message: error.localizedDescription)
            return
        }
        guard let key = config.apiKey, !key.isEmpty else {
            failQueuedTaskStart(queueTaskID, reason: "缺少 API Key")
            setStatus("Connection error", color: .systemRed, hint: "缺少 API Key。")
            workspace.appendAudit(kind: "error", message: "缺少 API Key，未启动任务")
            return
        }
        _ = key
        speechOutput.stop(reason: "new_task")
        if resumeFrom == nil {
            // 新任务已发送：清空 Composer 与持久化草稿（Workspace 历史仍保留，可回退/复用）。
            draftedVoiceText = nil
            setComposerText("")
        }
        clearStoredDraft()
        draftedVoiceText = nil
        let effectiveOrigin: SpeechTaskOrigin = (origin == .voice || resumeFrom?.speechOrigin == .voice) ? .voice : .text
        setCurrentSpeechOrigin(effectiveOrigin)
        steeringQueue.clear()
        if let resumed = resumeFrom {
            if !resumed.pendingSteeringItems.isEmpty {
                steeringQueue.replace(with: resumed.pendingSteeringItems)
            } else if let steer = resumed.pendingSteering?.trimmingCharacters(in: .whitespacesAndNewlines), !steer.isEmpty {
                _ = steeringQueue.enqueue(text: steer, source: resumed.speechOrigin == .voice ? "voice" : "legacy")
            }
        }
        recoveryCheckpoint = nil
        currentTaskPrompt = prompt
        replyText = ""
        replyIsError = false
        roundUnexecutedPreview = nil
        roundUnexecutedPreviewRetryAvailable = false
        running = true
        physicalInputAutoPaused = false
        physicalInputGraceUntil = Date().addingTimeInterval(1.5)
        voiceGraceUntil = nil
        runToken = UUID()
        let token = runToken
        stopController.reset()
        pauseController.reset()
        let resumed = resumeFrom
        let effectiveDryRun = resumed?.dryRun ?? dryRun
        var snapshot = settings
        // 恢复时沿用原任务保存的安全复核配置（若无旧字段则用当前设置）。
        if let cp = resumed {
            if let enabled = cp.autoSafetyReviewEnabled { snapshot.autoSafetyReviewEnabled = enabled }
            if let strict = cp.safetyReviewStrictness, let parsed = SafetyReviewStrictness(rawValue: strict) {
                snapshot.safetyReviewStrictness = parsed
            }
            if let timeout = cp.confirmationTimeoutSeconds { snapshot.confirmationTimeoutSeconds = timeout }
        }
        let selectionRequest = DisplaySelectionRequest(
            mode: snapshot.displaySelectionMode,
            displayUUID: snapshot.displayUUID,
            showsCursor: snapshot.compositeVideoCursor
        )
        // 默认不设轮数上限，直到任务完成、模型停止或用户停止；dry-run 固定 1 轮。
        let maxSteps: Int = effectiveDryRun ? 1 : TaskStepBudget.unlimited
        let startStep = max(1, resumed?.nextStartStep ?? 1)
        let existingTask: TaskRecord? = resumed?.taskID.flatMap { workspace.task(id: $0) }
        let record: TaskRecord
        if let existing = existingTask {
            var mergedNoteIDs = existing.noteIDs
            for noteID in resumed?.linkedNoteIDs ?? [] where !mergedNoteIDs.contains(noteID) {
                mergedNoteIDs.append(noteID)
            }
            let updated = workspace.updateTask(id: existing.id) { task in
                task.status = "running"
                task.dryRun = effectiveDryRun
                task.maxSteps = maxSteps
                task.summary = ""
                task.noteIDs = mergedNoteIDs
            }
            record = updated ?? existing
        } else {
            record = workspace.addTask(TaskRecord(
                task: prompt,
                status: "running",
                dryRun: effectiveDryRun,
                steps: resumed?.step ?? 0,
                maxSteps: maxSteps,
                summary: "",
                noteIDs: resumed?.linkedNoteIDs ?? []
            ))
        }
        currentTaskID = record.id
        var checkpoint: TaskCheckpoint
        if var cp = resumed {
            cp.id = resumed?.id ?? cp.id
            cp.taskID = record.id
            cp.prompt = prompt
            cp.step = max(0, cp.step)
            cp.nextStep = startStep
            cp.totalSteps = maxSteps
            cp.dryRun = effectiveDryRun
            cp.autoSafetyReviewEnabled = snapshot.autoSafetyReviewEnabled
            cp.safetyReviewStrictness = snapshot.safetyReviewStrictness.rawValue
            cp.confirmationTimeoutSeconds = snapshot.confirmationTimeoutSeconds
            cp.linkedNoteIDs = workspace.taskNoteIDs(taskID: record.id)
            cp.taskOrigin = effectiveOrigin.rawValue
            if cp.canvasID == nil {
                let snapshot = currentCanvasSnapshot()
                cp.canvasID = snapshot.id
                cp.canvasGeometry = snapshot.geometry
            }
            cp.status = TaskCheckpoint.statusRunning
            cp.wasPaused = false
            syncPendingSteering(into: &cp)
            cp.updatedAt = Date()
            checkpoint = cp
        } else {
            let canvasSnapshot = currentCanvasSnapshot()
            checkpoint = TaskCheckpoint(
                prompt: prompt,
                step: 0,
                totalSteps: maxSteps,
                history: [],
                taskID: record.id,
                nextStep: 1,
                pendingSteering: nil,
                pendingSteeringItems: [],
                taskOrigin: effectiveOrigin.rawValue,
                linkedNoteIDs: workspace.taskNoteIDs(taskID: record.id),
                canvasID: canvasSnapshot.id,
                canvasGeometry: canvasSnapshot.geometry,
                dryRun: effectiveDryRun,
                autoSafetyReviewEnabled: snapshot.autoSafetyReviewEnabled,
                safetyReviewStrictness: snapshot.safetyReviewStrictness.rawValue,
                confirmationTimeoutSeconds: snapshot.confirmationTimeoutSeconds,
                status: TaskCheckpoint.statusRunning
            )
        }
        checkpointStore.save(checkpoint)
        let runtimeHistorySessionID = prepareRuntimeHistorySession(
            taskID: record.id,
            checkpointID: checkpoint.id,
            prompt: prompt,
            status: checkpoint.status,
            resumed: resumed != nil
        )
        let runQueueID = beginQueueTask(
            prompt: prompt,
            dryRun: effectiveDryRun,
            maxSteps: maxSteps,
            checkpoint: checkpoint,
            explicitID: queueTaskID
        )
        _ = physicalInputMonitor.start()
        let recordingDir = recorder.start(settings: snapshot)
        if resumed != nil {
            workspace.appendAudit(kind: "task", message: "恢复任务从第\(startStep)步继续 dryRun=\(effectiveDryRun) totalSteps=\(TaskStepBudget.limitText(maxSteps)) history=\(checkpoint.history.count): \(prompt)")
        } else {
            workspace.appendAudit(kind: "task", message: "开始任务 dryRun=\(effectiveDryRun) maxSteps=\(TaskStepBudget.limitText(maxSteps)): \(prompt)")
        }
        UIHelpers.runOnMain {
            self.updateSendButtonState()
            if snapshot.keepFocusInSkydive {
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKeyAndOrderFront(nil)
                self.focusComposerInput()
            }
            self.stylePauseButton()
            self.styleStopButton()
            self.setStatus(ComposerStatusPresentation.runningPrimary, color: UITheme.accentBlue, spinning: true, hint: resumed != nil ? "恢复中 · \(TaskStepBudget.progressText(step: startStep, maxSteps: maxSteps))" : "准备开始")
            if let recordingDir {
                self.statusHint.stringValue = "录制中：\(recordingDir.lastPathComponent)"
                self.statusHint.toolTip = self.statusHint.stringValue
            }
        }

        let captureConfig = ContinuousCaptureConfig(
            fps: snapshot.continuousCaptureFPS,
            maxLongEdge: snapshot.continuousCaptureMaxEdge,
            jpegQuality: snapshot.continuousCaptureQuality
        )
        let client = ModelClient(config: config)
        let runRecordID = record.id
        let initialCheckpoint = checkpoint
        let queueItemID = runQueueID
        let historySessionID = runtimeHistorySessionID
        // 任务级执行作用域：执行器/安全复核器/确认门/动作队列/打断控制/账本跨轮保留，任务结束统一收尾。
        let taskSafetyGate = SafetyGate()
        let taskSafetyModelReviewer: SafetyModelReviewing? = snapshot.autoSafetyReviewEnabled
            ? ModelSafetyReviewAdapter(config: config)
            : nil
        let taskSafetyReviewer = ActionSafetyReviewer(
            config: SafetyReviewConfig(
                enabled: snapshot.autoSafetyReviewEnabled,
                strictness: snapshot.safetyReviewStrictness
            ),
            modelReviewer: taskSafetyModelReviewer
        )
        let taskStreamSuspension = StreamActivitySuspension()
        let taskConfirmationBroker = ConfirmationBroker(suspension: taskStreamSuspension)
        let taskActionQueue = TaskActionQueue()
        let taskRunControl = TaskRunControl()
        let taskLedger = RoundExecutionLedger()
        let taskSafetyCoordinator = SynchronizedSafetyCoordinator()
        let taskCurrentRoundState = LockedBox<RoundExecutionState?>(nil)
        let taskFailureRecovery = LockedBox(StreamActionFailureRecovery())
        let taskProgressWaitRounds = LockedBox(0)
        let taskMonitor = self.physicalInputMonitor
        let taskFrameFreshness = FrameFreshnessMonitor()
        let initialPlaceholderMapper = CoordinateMapper(
            imageWidth: 1,
            imageHeight: 1,
            screenBounds: CGRect(x: 0, y: 0, width: 1, height: 1)
        )
        let taskExecutor = InputExecutor(
            dryRun: effectiveDryRun,
            safetyGate: taskSafetyGate,
            mapper: initialPlaceholderMapper,
            confirmationProvider: taskConfirmationBroker,
            confirmationTimeout: snapshot.confirmationTimeoutSeconds,
            config: InputExecutionConfig(settings: snapshot),
            environment: InputExecutorEnvironment(
                lastPhysicalInputProvider: { taskMonitor.lastPhysicalInputTimestamp() },
                cancelProvider: {
                    token != self.runToken
                        || self.stopController.shouldStop
                        || taskRunControl.isInterrupted
                        || (taskCurrentRoundState.get()?.isExecutionBlocked ?? false)
                },
                auditLog: { [weak self] line in
                    self?.workspace.appendAudit(kind: "safety", message: line)
                },
                safetyLifecycleObserver: { event in
                    switch event.phase {
                    case .started:
                        if event.kind == .interactiveConfirmation {
                            taskSafetyCoordinator.requestConfirmation(commandID: event.checkID)
                        }
                        let started = taskSafetyCoordinator.begin(checkID: event.checkID)
                        if case .safetyStarted(let payload) = started {
                            self.workspace.appendAudit(
                                kind: "safety",
                                message: "safetyStarted checkID=\(payload.checkID) kind=\(event.kind.rawValue) action=\(event.actionSummary)"
                            )
                        }
                    case .finished:
                        let outcome = event.outcome ?? .blocked
                        let finished: OfficialAppEvent
                        if event.kind == .interactiveConfirmation {
                            finished = taskSafetyCoordinator.resolveConfirmation(
                                commandID: event.checkID,
                                outcome: outcome,
                                explanation: event.explanation
                            )
                            if outcome == .allowed {
                                taskSafetyCoordinator.recordConfirmed(event.actionSummary)
                            }
                        } else {
                            finished = taskSafetyCoordinator.finish(
                                checkID: event.checkID,
                                outcome: outcome,
                                explanation: event.explanation
                            )
                        }
                        if case .safetyFinished(let payload) = finished {
                            self.workspace.appendAudit(
                                kind: "safety",
                                message: "safetyFinished checkID=\(payload.checkID) outcome=\(payload.outcome.rawValue) explanation=\(payload.explanation ?? "-")"
                            )
                        }
                    }
                },
                lastExternalTargetPIDProvider: { [weak self] in self?.externalTargetTracker.lastPID() },
                targetPIDAtPointProvider: { point in
                    WindowTargetResolver.ownerPID(at: point, excluding: Int32(getpid()))
                },
                externalTargetObserver: { [weak self] pid in
                    self?.externalTargetTracker.record(pid)
                },
                captureIdentityProvider: { taskFrameFreshness.current() },
                requiresFreshFrameToken: true
            ),
            safetyReviewer: taskSafetyReviewer,
            notesHandler: WorkspaceNotesActionHandler(workspace: self.workspace, taskID: runRecordID),
            taskQueueHandler: self
        )
        taskConfirmationBroker.setPresenter({ [weak self] request, completion in
            self?.presentBrokerConfirmation(request: request, completion: completion)
        }, dismisser: { [weak self] in
            self?.dismissConfirmationPanel()
        })
        let taskScope = TaskExecutionScope(
            safetyGate: taskSafetyGate,
            safetyReviewer: taskSafetyReviewer,
            confirmationBroker: taskConfirmationBroker,
            streamSuspension: taskStreamSuspension,
            actionQueue: taskActionQueue,
            runControl: taskRunControl,
            ledger: taskLedger,
            executor: taskExecutor
        )
        self.activeTaskScope = taskScope
        self.activeInputExecutorForE2E = taskExecutor
        runTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer { taskScope.finishTask() }
            var history = SessionHistory()
            for entry in initialCheckpoint.history {
                history.append(entry)
            }
            var conversation = LocalConversation()
            if !initialCheckpoint.conversation.isEmpty {
                conversation.importEntries(initialCheckpoint.conversation)
            }
            // 旧检查点或当前轮中途中断：history 始终兜底导入，避免恢复时丢失最近执行结果。
            conversation.importLegacyHistory(initialCheckpoint.history)
            var cp = initialCheckpoint
            var activeOrigin = initialCheckpoint.speechOrigin
            var endReason = "达到最大轮数"
            var finalMessage = ""
            var finalUnexecutedPreview: UnexecutedReplyPreview?
            var finalVisibleAnswer: String?
            var stepsDone = max(0, initialCheckpoint.step)
            var pendingFrame: AcquiredFrame?
            var consecutiveUnchangedRounds = 0
            var roundTaskPrompt = prompt
            var lastFrameFingerprint: FrameFingerprint?
            var previousRoundActions: [Action] = []
            var minSequenceForNextFrame: UInt64?
            var minTimestampForNextFrame: Date?
            var taskStatus = "completed"
            var streamFramesUsed = 0
            var fallbackFramesUsed = 0
            let captureSource = ContinuousScreenCapture(onIdentityChange: { identity in
                taskFrameFreshness.update(identity)
            })
            let frameSampler = TaskFrameSampler(
                source: captureSource,
                request: selectionRequest,
                config: captureConfig
            )
            if snapshot.continuousCaptureEnabled {
                let started = await frameSampler.startContinuous()
                if started {
                    self.workspace.appendAudit(kind: "capture", message: "连续屏幕感知已启动（SCStream \(captureConfig.fps)fps，最长边 \(captureConfig.maxLongEdge)，JPEG 质量 \(String(format: "%.2f", captureConfig.jpegQuality))）")
                } else {
                    let reason = await frameSampler.streamFailureReason ?? "未知原因"
                    self.workspace.appendAudit(kind: "capture", message: "连续屏幕感知启动失败，回退单帧抓屏：\(reason)")
                }
            } else {
                self.workspace.appendAudit(kind: "capture", message: "连续屏幕感知已关闭，使用单帧抓屏")
            }
            var axObserver: AXChangeObserver?
            if snapshot.accessibilityObserverEnabled {
                if AccessibilityService.shared.isTrusted {
                    let observer = AXChangeObserver()
                    let started = observer.startFrontmost()
                    if started.ok {
                        axObserver = observer
                        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                        let selfNote = frontPID == getpid() ? "（当前前台是 Skydive RE 自身）" : ""
                        self.workspace.appendAudit(kind: "ax", message: "AX 界面变化观察器已启动：\(started.message)\(selfNote)")
                    } else {
                        self.workspace.appendAudit(kind: "ax", message: "AX 界面变化观察器未启动，回退帧检测：\(started.message)")
                    }
                } else {
                    self.workspace.appendAudit(kind: "ax", message: "辅助功能未授权，跳过 AX 上下文与变化观察器（不重复弹权限框）")
                }
            } else {
                self.workspace.appendAudit(kind: "ax", message: "AX 变化观察器已关闭")
            }
            var axContextErrorLogged = false
            var axContextSkippedLogged = false
            // 物理输入打断后的下一轮帧上下文提示（单调时钟）与等新帧基准。
            var pendingUserInputMonotonic: Double?
            var physicalInterruptWallTime: Date?
            var physicalInterruptMinSequence: UInt64?
            do {
                if startStep <= maxSteps {
                for step in startStep...maxSteps {
                    if token != self.runToken { endReason = "已取消"; taskStatus = "stopped"; break }
                    if !self.pauseController.waitIfPaused(shouldStop: { self.stopController.shouldStop }) {
                        endReason = self.stopController.shouldStop ? "用户停止" : "因安全原因已停止"
                        taskStatus = "stopped"
                        break
                    }
                    // 物理输入接管后的下一轮：记录打断时钟并先等新帧；不整任务暂停、不弹窗。
                    if let interruption = taskRunControl.currentInterruption {
                        taskRunControl.clearInterruption()
                        if let wall = interruption.physicalInputWallTime, let monotonic = interruption.physicalInputMonotonic {
                            pendingUserInputMonotonic = monotonic
                            physicalInterruptWallTime = wall
                            physicalInterruptMinSequence = await frameSampler.currentStreamSequence()
                            self.workspace.appendAudit(
                                kind: "input",
                                message: "第\(step)轮开始前处理物理输入接管：等待打断之后的新帧（monotonic=\(String(format: "%.3f", monotonic))）"
                            )
                        }
                    }
                    // 修 s1 P2-5：每轮开始清空上一轮的未执行预览/可见回答，避免跨轮残留。
                    finalUnexecutedPreview = nil
                    finalVisibleAnswer = nil
                    self.setStatus("Ready", color: UITheme.accentBlue, spinning: true, hint: TaskStepBudget.progressText(step: step, maxSteps: maxSteps))
                    let roundPrepStart = Date()
                    let frameAcquireStart = Date()
                    var acquired: AcquiredFrame
                    var reusedFrame = false
                    if let interruptWall = physicalInterruptWallTime {
                        // 物理输入接管后先等打断墙钟之后的新帧；超时按既有单帧回退。
                        physicalInterruptWallTime = nil
                        let minSequence = physicalInterruptMinSequence
                        physicalInterruptMinSequence = nil
                        acquired = try await frameSampler.acquireInitialFrame(
                            maxAge: 1.0,
                            timeout: 1.0,
                            minSequence: minSequence,
                            minTimestamp: interruptWall
                        )
                        if acquired.source == .continuousStream, acquired.image.capturedAt >= interruptWall {
                            self.workspace.appendAudit(kind: "capture", message: "物理输入接管后已获取打断之后的新帧 seq=\(acquired.sequence) source=\(acquired.source.rawValue) captured_after_interrupt=true")
                        } else {
                            self.workspace.appendAudit(kind: "capture", message: "物理输入接管后等待新帧超时，按既有单帧回退继续 seq=\(acquired.sequence) source=\(acquired.source.rawValue)")
                        }
                        pendingFrame = nil
                    } else if let pending = pendingFrame {
                        acquired = pending
                        pendingFrame = nil
                        reusedFrame = true
                    } else {
                        let acquisition = TaskLoopPolicy.frameAcquisitionPlan(for: previousRoundActions, config: captureConfig)
                        acquired = try await frameSampler.acquireInitialFrame(
                            maxAge: acquisition.maxAge,
                            timeout: acquisition.timeout,
                            minSequence: minSequenceForNextFrame,
                            minTimestamp: minTimestampForNextFrame
                        )
                    }
                    minSequenceForNextFrame = nil
                    minTimestampForNextFrame = nil
                    let roundFrameCaptureMs = reusedFrame ? nil : LocalTelemetrySample.ms(since: frameAcquireStart)
                    let frame = acquired.image
                    if captureSource.currentCaptureIdentity == nil {
                        taskFrameFreshness.update(CaptureIdentity(
                            generation: acquired.displayGeneration,
                            displayID: acquired.displayID
                        ))
                    }
                    self.e2eRoundFramePixel.set(CGSize(width: frame.pixelWidth, height: frame.pixelHeight))
                    self.e2eRoundDisplayBounds.set(frame.displayBounds)
                    lastFrameFingerprint = frame.fingerprint
                    switch acquired.source {
                    case .continuousStream: streamFramesUsed += 1
                    case .screenshotFallback: fallbackFramesUsed += 1
                    }
                    let displayContext = ScreenshotContext(captured: frame, displays: ScreenCaptureService.onlineDisplays())
                    self.workspace.appendAudit(
                        kind: "capture",
                        message: "第\(step)轮抓屏 source=\(acquired.source.rawValue) seq=\(acquired.sequence) changed=\(acquired.changed) \(frame.displayLabel) cursor=\(frame.cursorLocation.map { "(\(Int($0.x)),\(Int($0.y)))" } ?? "-") onSelected=\(frame.cursorOnSelectedDisplay)"
                    )
                    if token != self.runToken { endReason = "已取消"; taskStatus = "stopped"; break }
                    if !self.pauseController.waitIfPaused(shouldStop: { self.stopController.shouldStop }) {
                        endReason = "用户停止"; taskStatus = "stopped"; break
                    }
                    self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "\(config.model) · \(TaskStepBudget.progressText(step: step, maxSteps: maxSteps)) · 屏 \(frame.displayID)")
                    var effectivePrompt = prompt
                    let steerItems = self.takePendingSteeringItems()
                    if !steerItems.isEmpty {
                        let injection = SteeringInjection.build(items: steerItems, basePrompt: prompt)
                        effectivePrompt = injection.prompt
                        for line in injection.historyLines { history.append(line) }
                        for line in injection.auditLines {
                            self.workspace.appendAudit(kind: "steering", message: line)
                        }
                        if injection.hasVoiceOrigin {
                            activeOrigin = .voice
                            cp.taskOrigin = SpeechTaskOrigin.voice.rawValue
                            self.setCurrentSpeechOrigin(.voice)
                        }
                        // 消费后立刻落检查点：steering 已写入历史，pending 清空；崩溃恢复既不丢失也不重复注入。
                        cp.pendingSteeringItems = []
                        cp.pendingSteering = nil
                        cp.history = Array(history.entries.suffix(40))
                        cp.conversation = conversation.entries
                        cp.updatedAt = Date()
                        self.checkpointStore.save(cp)
                    }
                    roundTaskPrompt = effectivePrompt
                    let notesPayload: NotesContextPayload? = (snapshot.notesContextEnabled && snapshot.notesContextMaxChars > 0)
                        ? self.workspace.notesContextPayload(
                            taskID: runRecordID,
                            maxChars: snapshot.notesContextMaxChars,
                            includeRecent: snapshot.notesContextIncludeRecent
                        )
                        : nil
                    var axPayload: AXContextPayload?
                    if let axOptions = TaskLoopPolicy.axCaptureOptions(
                        enabled: snapshot.accessibilityContextEnabled,
                        maxChars: snapshot.accessibilityContextMaxChars
                    ) {
                        let capturedAX = AccessibilityService.shared.contextPayload(
                            maxChars: snapshot.accessibilityContextMaxChars,
                            options: axOptions
                        )
                        axPayload = capturedAX.payload
                        if let error = capturedAX.error, !axContextErrorLogged {
                            axContextErrorLogged = true
                            self.workspace.appendAudit(kind: "ax", message: "AX 上下文读取失败（本轮不注入）：\(error)")
                        }
                    } else if snapshot.accessibilityContextEnabled, !axContextSkippedLogged {
                        axContextSkippedLogged = true
                        self.workspace.appendAudit(kind: "ax", message: "AX 上下文字符预算为 0，本轮跳过 AX 抓取")
                    }
                    let screenshotDescription = "第\(step)轮截图：displayID=\(frame.displayID)，像素=\(frame.pixelWidth)x\(frame.pixelHeight)，来源=\(acquired.source.rawValue)，帧序号=\(acquired.sequence)，变化=\(acquired.changed)，光标=\(frame.cursorLocation.map { "(\(Int($0.x)),\(Int($0.y)))" } ?? "-")"
                    let roundObservationText = "第\(step)轮观察：任务=\(effectivePrompt)；截图=\(screenshotDescription)；\(displayContext.promptText)" + (axPayload?.text.isEmpty == false ? "；已注入 AX 界面数据" : "") + (notesPayload?.text.isEmpty == false ? "；已注入笔记数据" : "")
                    self.setStatus("Waiting", color: UITheme.accentBlue, spinning: true, hint: "\(config.model) · 第\(step)轮 · 准备请求模型…")
                    let mapper = CoordinateMapper(
                        imageWidth: Double(frame.pixelWidth),
                        imageHeight: Double(frame.pixelHeight),
                        screenBounds: frame.displayBounds
                    )
                    // 任务级执行器跨轮保留 held 键鼠/复核状态/拒绝记忆；每轮只更新坐标映射器与轮次上下文。
                    taskScope.executor.mapper = mapper
                    taskScope.confirmationBroker.beginRound()
                    taskScope.streamSuspension.reset()
                    taskScope.ledger.reset()
                    taskScope.actionQueue.resetRoundCounter(step)
                    let roundFrameToken = acquired.token
                    let roundLastActionCompletedAt = LockedBox<Date?>(nil)
                    var stopRound = false
                    var roundReason: String?
                    let axBaseline = Date().timeIntervalSince1970
                    var officialAdapter = OfficialStreamingAdapter()
                    var officialPreviewTracker = OfficialPreviewTracker()
                    var previewUnsupportedLogged: Set<String> = []
                    var adapterFinalized = false
                    var modelReplyContent = ""
                    var didReceiveModelDelta = false
                    var executedActionCount = 0
                    var executedActions: [Action] = []
                    var roundActionResults: [String] = []
                    var roundSafeActionSummaries: [String] = []
                    var roundSafeOutcomeSummaries: [String] = []
                    var roundVisibleAnswer = ""
                    var roundDeferredProgressMessage: String?
                    var reasoningCharacters = 0
                    var modelElapsedSeconds = 0.0
                    var modelFinishReason: String?
                    var modelTelemetryEmitted = false
                    var roundActionDurationMs = 0.0
                    var roundModelRoundTripMs: Double?
                    var roundContinuationNote: String?
                    var roundStreamSeq: UInt64 = 0
                    var roundConsumerStopped = false
                    let roundState = RoundExecutionState(recoveryBox: taskFailureRecovery)
                    taskCurrentRoundState.set(roundState)

                    func applyPreviewUpdate(_ update: OfficialCommandUpdate) {
                        if let change = officialPreviewTracker.apply(update) {
                            if change.removed || change.snapshot == nil {
                                if !effectiveDryRun {
                                    AnnotationOverlayController.shared.clearTransientPreview(id: change.id)
                                }
                            } else if let snapshot = change.snapshot {
                                if !effectiveDryRun {
                                    let annotations = OfficialPreviewAnnotationBuilder.annotations(
                                        for: snapshot,
                                        mapper: mapper,
                                        displayID: frame.displayID,
                                        createdAt: Date().timeIntervalSince1970
                                    )
                                    AnnotationOverlayController.shared.setTransientPreview(id: snapshot.id, annotations: annotations)
                                }
                                for note in snapshot.unsupportedFields where previewUnsupportedLogged.insert(note).inserted {
                                    self.workspace.appendAudit(
                                        kind: "annotation",
                                        message: "官方 Update 预览未支持字段（已忽略，不影响命令执行）：\(note)"
                                    )
                                }
                            }
                        }
                    }

                    func appendContinuationNote(_ note: String) {
                        let cleaned = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return }
                        if let existing = roundContinuationNote, !existing.isEmpty {
                            roundContinuationNote = existing + "\n" + cleaned
                        } else {
                            roundContinuationNote = cleaned
                        }
                    }

                    /// 动作队列消费者（专用串行队列 io.github.cleanroom.skydive-re.action-queue 线程）：
                    /// 按 FIFO 执行本轮入队的动作/完成信号；结果只写入 RoundExecutionState/账本与审计，任务循环在轮末 barrier 后统一合并。
                    func handleQueuedAction(_ queued: QueuedAction, index queueIndex: Int, total queueTotal: Int) {
                        let action = queued.action
                        // 已中止/已打断：跳过尚未执行的排队动作（正在执行的动作不受影响）。
                        if roundState.isExecutionBlocked || taskScope.runControl.isInterrupted { return }
                        if token != self.runToken {
                            roundState.abort(reason: "userStop", stopReason: "已取消", status: TaskCheckpoint.statusStopped)
                            _ = taskScope.releaseAllHeldInputs()
                            return
                        }
                        if !self.pauseController.waitIfPaused(shouldStop: { self.stopController.shouldStop || token != self.runToken }) {
                            roundState.abort(
                                reason: "userStop",
                                stopReason: self.stopController.shouldStop ? "用户停止" : "因安全原因已停止",
                                status: TaskCheckpoint.statusStopped
                            )
                            _ = taskScope.releaseAllHeldInputs()
                            return
                        }
                        if taskScope.runControl.isInterrupted { return }
                        if case .done(let message) = action {
                            let priorActions = roundState.executedActions
                            let progressRounds = TaskLoopPolicy.isProgressMessage(message, task: roundTaskPrompt)
                                ? taskProgressWaitRounds.get() : 0
                            let decision = TaskLoopPolicy.doneDecision(
                                priorActions: priorActions,
                                message: message,
                                task: roundTaskPrompt,
                                consecutiveProgressRounds: progressRounds
                            )
                            switch decision {
                            case .deferUntilVerified(let progress):
                                let progressText = (progress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                let isProgress = TaskLoopPolicy.isProgressMessage(message, task: roundTaskPrompt)
                                taskProgressWaitRounds.set(isProgress ? taskProgressWaitRounds.get() + 1 : 0)
                                let prefix = TaskLoopPolicy.hasInterfaceAction(priorActions) ? "界面动作后输出 done" : "输出加载/等待进度 done"
                                let line = "第\(step)轮\(prefix)「\(progressText.isEmpty ? "(无文本)" : progressText)」：仅作为进度提示，不结束任务；继续下一轮抓新截图确认"
                                let safeOutcome = isProgress
                                    ? "加载/等待进度 done 仅作为进度提示（未完成，继续观察）"
                                    : "界面动作后的 done 仅作为进度提示（未确认完成）"
                                roundState.markDeferredDone(progress: progressText, line: line, safeOutcome: safeOutcome)
                                self.workspace.appendAudit(kind: "model", message: line)
                                taskScope.actionQueue.discardPending()
                                return
                            case .waitForUser(let reason):
                                let waitMessage = TaskLoopPolicy.waitForUserDisplayMessage(for: reason)
                                let line = "第\(step)轮模型请求用户处理「\(reason)」：暂停并保存断点，不标记完成；等待用户登录/确认后继续原任务「\(prompt)」"
                                roundState.markWaitForUser(
                                    reason: reason,
                                    displayMessage: waitMessage,
                                    line: line,
                                    safeOutcome: "需要用户处理（任务未完成，已暂停并保存原任务断点）"
                                )
                                self.workspace.appendAudit(kind: "model", message: line)
                                taskScope.actionQueue.discardPending()
                                _ = taskScope.releaseAllHeldInputs()
                                return
                            case .complete:
                                break
                            }
                        }
                        let actionIndex = roundState.executedCount
                        if taskScope.safetyGate.wouldExceedActionLimit(action, index: actionIndex) {
                            // 安全软截断：达到单轮动作上限后不再执行本轮剩余命令，也不把任务判成阻断/失败；
                            // 已执行动作保留，程序结束本轮抓新截图，下一轮由模型基于实际画面继续。
                            let line = "第\(step)轮动作过多（超过极端防失控软上限 \(taskScope.safetyGate.maxActionsPerStep)）：剩余动作留到下一轮继续，不影响任务"
                            roundState.markActionLimit(line: line, safeOutcome: "本轮动作较多，剩余动作留到下一轮继续")
                            self.workspace.appendAudit(kind: "execution", message: line)
                            taskScope.actionQueue.discardPending()
                            return
                        }
                        self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "\(actionIndex + 1) · \(action.summary)")
                        let actionStart = Date()
                        let record = taskScope.executor.executeQueued(queued, index: actionIndex, total: max(actionIndex + 1, 1))
                        let finishedAt = Date()
                        if case .failed(let reason) = record.outcome, reason.hasPrefix("截图已过期：") {
                            let feedback = "第\(step)轮动作「\(action.name)」未执行：\(reason)（已丢弃本轮剩余动作）"
                            roundState.recordRecoverableFeedback(
                                feedback,
                                safeOutcome: "截图已过期，已拒绝执行并请求重新观察"
                            )
                            self.workspace.appendAudit(kind: "execution", message: feedback)
                            roundState.setAbortReasonOnly("frameStale")
                            taskScope.actionQueue.discardPending()
                            return
                        }
                        let entry = RoundExecutionEntry(
                            queuedAction: queued,
                            index: actionIndex,
                            total: max(actionIndex + 1, 1),
                            record: record,
                            startedAt: actionStart,
                            finishedAt: finishedAt
                        )
                        taskScope.ledger.append(entry)
                        let safeAction = ConversationRoundSummary.safeActionSummary(action)
                        let safeOutcome = ConversationRoundSummary.safeOutcomeSummary(for: action, outcome: record.outcome)
                        let isReadOnlyResult = ReadOnlyResultFormatter.isReadOnlyAction(action)
                        let readOnlyObservation = isReadOnlyResult
                            ? ReadOnlyResultFormatter.observe(action: action, outcome: record.outcome)
                            : nil
                        if let readOnlyObservation {
                            roundState.recordCommandResult(readOnlyObservation.render())
                        }
                        let line: String
                        if isReadOnlyResult {
                            // 只读原文可能含完整剪贴板/AX 文本，审计与历史仅落脱敏单行摘要。
                            line = ReadOnlyPersistenceFormatter.auditLine(step: step, action: action, outcome: record.outcome)
                        } else {
                            line = "第\(step)轮 \(action.summary) -> \(outcomeText(record.outcome))"
                        }
                        roundState.recordExecuted(entry: entry, line: line, safeAction: safeAction, safeOutcome: safeOutcome)
                        roundLastActionCompletedAt.set(finishedAt)
                        self.workspace.appendAudit(kind: "action", message: line)
                        _ = queued.rawLine
                        switch record.outcome {
                        case .done(let message):
                            roundState.setFinalMessage(message)
                            roundState.abort(reason: "done", stopReason: "模型完成", status: TaskCheckpoint.statusCompleted)
                            taskScope.actionQueue.discardPending()
                            _ = taskScope.releaseAllHeldInputs()
                        case .stopped(let reason):
                            // 安全/强制 stop、hangup 不得显示为“任务完成”，保留可恢复断点语义。
                            self.workspace.appendAudit(kind: "safety", message: "模型安全停止（\(action.summary)）：\(reason)")
                            roundState.abort(reason: "modelStop", stopReason: "模型安全停止", status: TaskCheckpoint.statusStopped, clearFinalMessage: true)
                            taskScope.actionQueue.discardPending()
                            _ = taskScope.releaseAllHeldInputs()
                        case .blocked(let reason):
                            if isReadOnlyResult {
                                // 只读动作被阻止（如 AX 权限不足）只记录结果，不阻塞任务继续下一轮。
                                let feedback = ReadOnlyPersistenceFormatter.failureFeedback(
                                    step: step,
                                    action: action,
                                    outcome: record.outcome
                                )
                                roundState.recordRecoverableFeedback(feedback, safeOutcome: "只读动作被阻止，已记录结果并继续")
                                self.workspace.appendAudit(kind: "execution", message: feedback)
                                break
                            }
                            if taskScope.runControl.isInterrupted {
                                taskScope.actionQueue.discardPending()
                                _ = taskScope.releaseAllHeldInputs()
                                return
                            }
                            roundState.abort(reason: "blocked", stopReason: "安全阻断", status: TaskCheckpoint.statusBlocked, message: "被安全策略阻断：\(reason)")
                            taskScope.actionQueue.discardPending()
                            _ = taskScope.releaseAllHeldInputs()
                        case .failed(let reason):
                            if isReadOnlyResult {
                                // 只读动作失败/权限不足同样不阻塞任务，交由下一轮模型根据 ok=false 结果自行调整。
                                let feedback = ReadOnlyPersistenceFormatter.failureFeedback(
                                    step: step,
                                    action: action,
                                    outcome: record.outcome
                                )
                                roundState.recordRecoverableFeedback(feedback, safeOutcome: "只读动作失败，已记录结果并继续")
                                self.workspace.appendAudit(kind: "execution", message: feedback)
                                break
                            }
                            switch roundState.recordFailure(record.outcome, action: action, step: step) {
                            case .recoverable(let feedback, _):
                                roundState.recordRecoverableFeedback(feedback, safeOutcome: "动作 \(action.name) 失败，已反馈纠错")
                                self.workspace.appendAudit(kind: "execution", message: feedback)
                            case .exhausted(let feedback, _):
                                roundState.recordRecoverableFeedback(feedback, safeOutcome: "动作 \(action.name) 失败，已反馈纠错")
                                self.workspace.appendAudit(kind: "execution", message: feedback)
                                roundState.abort(reason: "failed", stopReason: "动作失败", status: TaskCheckpoint.statusFailed, message: "动作失败：\(reason)")
                                taskScope.actionQueue.discardPending()
                                _ = taskScope.releaseAllHeldInputs()
                            case .blocked(let blockReason):
                                roundState.abort(reason: "blocked", stopReason: "安全阻断", status: TaskCheckpoint.statusBlocked, message: "被安全策略阻断：\(blockReason)")
                                taskScope.actionQueue.discardPending()
                                _ = taskScope.releaseAllHeldInputs()
                            case .stopped(let stopReason):
                                roundState.abort(reason: "modelStop", stopReason: "模型安全停止", status: TaskCheckpoint.statusStopped, message: stopReason, clearFinalMessage: true)
                                taskScope.actionQueue.discardPending()
                                _ = taskScope.releaseAllHeldInputs()
                            case .succeeded:
                                break
                            }
                        default:
                            _ = roundState.recordFailure(record.outcome, action: action, step: step)
                        }
                    }
                    taskScope.actionQueue.setHandler { queued, index, total in
                        handleQueuedAction(queued, index: index, total: total)
                    }

                    func handleStreamEvents(_ events: [OfficialAdapterEvent]) {
                        for event in events {
                            if case .update(let update) = event {
                                // Update 生命周期始终消费：begin/delta 更新临时预览，ready/cancelled 移除预览；
                                // 即使在停止/错误收尾阶段也要处理 cancelled，避免残留 pending 预览。
                                applyPreviewUpdate(update)
                                continue
                            }
                            if case .unexecutedPreview(let preview) = event {
                                // 未执行原文只展示、记录预览，不执行、不当回答；即使 done 已结束本轮也保留尾随文字预览。
                                finalUnexecutedPreview = preview
                                let reasonText = preview.reason == .proseWithoutDone ? "无有效命令或 done" : "done 后的未执行文字"
                                self.workspace.appendAudit(
                                    kind: "model",
                                    message: "第\(preview.step)轮未执行原文预览（\(reasonText)，\(preview.rawLineCount) 行，仅展示，不会执行，也不会当作回答）：\(self.safeHistorySummary(preview.text, maxChars: 240))"
                                )
                                self.recordRuntimeHistory(
                                    sessionID: historySessionID,
                                    taskID: runRecordID,
                                    checkpointID: cp.id,
                                    role: "assistant",
                                    kind: "unexecuted_preview",
                                    text: "未执行原文预览（仅展示，不会执行；原因: \(preview.reason.rawValue)，第 \(preview.step) 步，\(preview.rawLineCount) 行）：\n\(preview.text)",
                                    metadata: [
                                        "reason": preview.reason.rawValue,
                                        "step": String(preview.step),
                                        "raw_line_count": String(preview.rawLineCount)
                                    ]
                                )
                                // 预览不立即中止：已入队的 done/动作仍可执行，本轮末尾统一转暂停保留断点（ADR-5 / P2-6）。
                                roundConsumerStopped = true
                                continue
                            }
                            if roundConsumerStopped || roundState.abortReason != nil || taskScope.runControl.isInterrupted { break }
                            switch event {
                            case .action(let action, _, let rawLine):
                                roundStreamSeq += 1
                                let queued = QueuedAction(
                                    round: step,
                                    streamSeq: roundStreamSeq,
                                    action: action,
                                    rawLine: rawLine,
                                    frameToken: roundFrameToken
                                )
                                taskScope.actionQueue.enqueue(queued)
                            case .cancelConfirmation(let command, let rawLine):
                                roundStreamSeq += 1
                                let cancelledCount = taskScope.confirmationBroker.cancelQueued(
                                    upTo: roundStreamSeq,
                                    reason: "模型请求 cancelConfirmation"
                                )
                                let didCancelPending = cancelledCount > 0
                                let cancelledEvent = taskSafetyCoordinator.cancelConfirmation()
                                var note = "cancelConfirmation："
                                if case .safetyFinished(let payload) = cancelledEvent {
                                    note += "安全协调器取消 checkID=\(payload.checkID) outcome=\(payload.outcome.rawValue)"
                                } else {
                                    note += "安全协调器无等待中的确认"
                                }
                                note += didCancelPending ? "；已取消等待中的确认面板" : "；当前没有等待中的确认面板"
                                let line = "\(note) · \(command.kind.rawValue) \(rawLine.prefix(80))"
                                roundState.appendEventLine(
                                    line,
                                    safeAction: "取消等待中的确认",
                                    safeOutcome: didCancelPending ? "已取消确认面板" : "没有等待中的确认"
                                )
                                self.workspace.appendAudit(kind: "safety", message: line)
                                _ = taskScope.releaseAllHeldInputs()
                            case .reply(let answer, let rawLine):
                                if !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    finalVisibleAnswer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                                roundStreamSeq += 1
                                let action = Action.done(message: answer.isEmpty ? nil : answer)
                                let queued = QueuedAction(
                                    round: step,
                                    streamSeq: roundStreamSeq,
                                    action: action,
                                    rawLine: rawLine,
                                    frameToken: roundFrameToken
                                )
                                taskScope.actionQueue.enqueue(queued)
                            case .modelOnly(let command, let rawLine, let reason):
                                let line = "官方风格命令仅保留模型（未执行）：\(command.kind.rawValue) \(rawLine.prefix(120)) -> \(reason)"
                                roundState.appendEventLine(line, safeAction: "仅解析未执行命令 \(command.kind.rawValue)", safeOutcome: "未执行")
                                self.workspace.appendAudit(kind: "model", message: line)
                            case .parseError(let message):
                                if let proseHint = TaskFailurePresentation.proseWithoutDonePauseMessage(for: message) {
                                    // 模型只给了纯文字没有显式 done：不把原文放入气泡，也不让任务停在“响应中”；暂停并给出明确重试提示。
                                    roundState.abort(reason: "parseError", stopReason: "模型未按 done 协议回复", status: TaskCheckpoint.statusPaused, message: proseHint)
                                    roundConsumerStopped = true
                                    _ = taskScope.releaseAllHeldInputs()
                                } else {
                                    switch roundState.recordParseError(message, step: step) {
                                    case .recoverable(let feedback, _):
                                        roundState.recordRecoverableFeedback(feedback, safeOutcome: "命令解析失败，已反馈纠错")
                                        self.workspace.appendAudit(kind: "execution", message: feedback)
                                        // 解析错误会终止本回复剩余行，但不终止任务；已入队的完整动作仍执行，下一轮携带纠错反馈继续。
                                        roundState.setAbortReasonOnly("recoverableParseError")
                                        roundConsumerStopped = true
                                    case .exhausted(let feedback, _):
                                        roundState.recordRecoverableFeedback(feedback, safeOutcome: "命令解析失败，已反馈纠错")
                                        self.workspace.appendAudit(kind: "execution", message: feedback)
                                        roundState.abort(reason: "parseError", stopReason: "模型输出解析失败", status: TaskCheckpoint.statusFailed, message: "模型输出解析失败：\(message)")
                                        roundConsumerStopped = true
                                        _ = taskScope.releaseAllHeldInputs()
                                    case .blocked(let reason):
                                        roundState.abort(reason: "blocked", stopReason: "安全阻断", status: TaskCheckpoint.statusBlocked, message: "被安全策略阻断：\(reason)")
                                        roundConsumerStopped = true
                                        _ = taskScope.releaseAllHeldInputs()
                                    case .stopped(let reason):
                                        roundState.abort(reason: "modelStop", stopReason: "模型安全停止", status: TaskCheckpoint.statusStopped, message: reason, clearFinalMessage: true)
                                        roundConsumerStopped = true
                                        _ = taskScope.releaseAllHeldInputs()
                                    case .succeeded:
                                        break
                                    }
                                }
                            case .update:
                                break
                            case .unexecutedPreview:
                                break
                            }
                        }
                    }

                    /// 所有终止路径（用户停止/任务切换/取消/解析失败/截断/正常结束）统一收尾适配器，
                    /// 取消未 ready 预览并处理 cancelled 事件，清理界面临时预览；确保只执行一次。
                    func finalizeAdapter(truncated: Bool = false, forceCancel: Bool = false) {
                        guard !adapterFinalized else { return }
                        adapterFinalized = true
                        let executedSoFar = roundState.executedCount
                        let abortNow = roundState.abortReason
                        let preserveTail = abortNow == nil
                            || abortNow == "done"
                            || abortNow == "deferredDone"
                            || abortNow == "waitForUser"
                            || abortNow == "unexecutedPreview"
                        let tail: [OfficialAdapterEvent]
                        if truncated {
                            if executedSoFar > 0 {
                                // 已经执行的批量动作保留；达到 max_tokens/过滤上限时只丢弃不完整尾部并继续下一轮新截图，不把整个任务判失败。
                                let line = "第\(step)轮模型输出达到长度/过滤上限被截断：已执行 \(executedSoFar) 个动作，停止执行不完整尾部并抓取新截图继续"
                                roundState.markTruncated(line: line, safeOutcome: "模型输出被截断，已执行动作保留，下一轮抓新截图继续")
                                self.workspace.appendAudit(kind: "model", message: line)
                            }
                            tail = officialAdapter.finish(truncated: true)
                        } else if preserveTail {
                            // 显式 done 之后的尾随文字仍由 finish() 产出一次未执行预览，不能走 cancel 丢掉（P2-6 / ADR-5）。
                            tail = officialAdapter.finish(truncated: false)
                        } else {
                            // 错误/取消/超时路径：丢弃尚未成行的半截命令与未消费事件，避免超时后仍执行尾部动作。
                            tail = officialAdapter.cancel()
                        }
                        handleStreamEvents(tail)
                        officialPreviewTracker.reset()
                        if !effectiveDryRun {
                            AnnotationOverlayController.shared.clearAllTransientPreviews()
                        }
                    }

                    let frameContext = OfficialFrameContext.live(
                        date: Date(),
                        uptime: ProcessInfo.processInfo.systemUptime,
                        frameCapturedAt: frame.capturedAt,
                        roundTripTimeMs: nil,
                        heldModifiers: taskScope.executor.heldModifierSnapshot(),
                        confirmedCommands: taskSafetyCoordinator.recentConfirmedCommands,
                        userInputMonotonic: pendingUserInputMonotonic,
                        customInstructions: snapshot.customInstructions,
                        localTelemetry: self.telemetryRecorder.latest()
                    )
                    pendingUserInputMonotonic = nil
                    self.workspace.appendAudit(
                        kind: "model",
                        message: "第\(step)轮逐帧上下文：date=\(frameContext.date) time=\(frameContext.time) monotonic=\(frameContext.monotonicTime.map { String(format: "%.3f", $0) } ?? "absent") frame=\(frameContext.frameTime.map { String(format: "%.3f", $0) } ?? "absent") rtt=\(frameContext.roundTripTimeMs.map { String(format: "%.3fms", $0) } ?? "absent") local_telemetry=\(frameContext.localTelemetry?.summaryLine ?? "absent") held=[\(frameContext.heldModifiers.joined(separator: ","))] confirmed=\(frameContext.confirmedCommands.count) user_input=\(frameContext.userInputMonotonic.map { String(format: "%.3f", $0) } ?? "absent")"
                    )
                    let prepMs = LocalTelemetrySample.ms(since: roundPrepStart) ?? 0
                    self.workspace.appendAudit(
                        kind: "model",
                        message: "第\(step)轮请求准备耗时：\(String(format: "%.1f", prepMs))ms（抓屏/上下文/请求体，不含模型调用）"
                    )
                    let modelRoundTripStart = Date()
                    var activeModel = config.model
                    var streamThrown: Error?
                    do {
                        let streamReply = try await client.stream(
                            task: effectivePrompt,
                            imageJPEG: frame.jpegData,
                            imageWidth: frame.pixelWidth,
                            imageHeight: frame.pixelHeight,
                            step: step,
                            maxSteps: maxSteps,
                            history: [],
                            conversation: conversation,
                            screenshotDescription: screenshotDescription,
                            customInstructions: snapshot.customInstructions,
                            modelSpeed: snapshot.modelSpeed,
                            reasoningEffort: snapshot.reasoningEffort,
                            displayContext: displayContext,
                            notesContext: notesPayload,
                            accessibilityContext: axPayload,
                            frameContext: frameContext,
                            localHistoryContext: self.localStore?.historyContextText(sessionID: historySessionID, limit: 8, maxChars: 1200),
                            localMemoryContext: self.localStore?.memoryContextText(maxChars: 1000),
                            onContentDelta: { [weak self] delta in
                                guard let self else { return }
                                modelReplyContent += delta
                                if !didReceiveModelDelta {
                                    didReceiveModelDelta = true
                                    self.setStatus("Generating", color: UITheme.accentBlue, spinning: true, hint: ModelRequestStatusPresentation.hint(
                                        for: .contentStarted(attempt: 1, maxAttempts: max(1, config.maxRetries + 1)),
                                        model: activeModel,
                                        step: step
                                    ))
                                }
                                if roundConsumerStopped || taskScope.runControl.isInterrupted { return }
                                let abortNow = roundState.abortReason
                                // done/deferredDone 后仍继续消费：让适配器把尾随文字缓存到 postDoneBuffer，finish() 才能产出未执行预览（P2-6 / ADR-5）。
                                if abortNow != nil && abortNow != "done" && abortNow != "deferredDone" { return }
                                let events = officialAdapter.consume(delta)
                                handleStreamEvents(events)
                            },
                            shouldCancel: {
                                token != self.runToken || self.stopController.shouldStop || roundState.abortReason != nil || taskScope.runControl.isInterrupted
                            },
                            onEvent: { [weak self] event in
                                guard let self else { return }
                                let update = ModelRequestEventUIBridge.apply(event, model: activeModel, step: step)
                                if let nextModel = update.nextModel {
                                    activeModel = nextModel
                                }
                                if let auditMessage = update.auditMessage {
                                    self.workspace.appendAudit(kind: "model", message: auditMessage)
                                }
                                if let rawStatus = update.rawStatus, let hint = update.hint {
                                    self.setStatus(rawStatus, color: UITheme.accentBlue, spinning: true, hint: hint)
                                }
                            },
                            timeoutSuspension: taskScope.streamSuspension
                        )
                        roundModelRoundTripMs = LocalTelemetrySample.ms(since: modelRoundTripStart)
                        modelReplyContent = streamReply.content
                        modelElapsedSeconds = streamReply.elapsed
                        modelFinishReason = streamReply.finishReason
                        reasoningCharacters = streamReply.reasoningCharacters
                        let firstResponseText = streamReply.timeToResponse.map { String(format: "%.2f", $0) + "s" } ?? "-"
                        let firstOutputText = streamReply.timeToFirstOutput.map { String(format: "%.2f", $0) + "s" } ?? "-"
                        let firstContentText = streamReply.timeToFirstContent.map { String(format: "%.2f", $0) + "s" } ?? "-"
                        self.workspace.appendAudit(
                            kind: "model",
                            message: "第\(step)轮流式结束：耗时 \(String(format: "%.2f", streamReply.elapsed))s finish=\(streamReply.finishReason ?? "-") reasoning_chars=\(streamReply.reasoningCharacters) content_chars=\(streamReply.content.count) actions=\(roundState.executedCount) 首包=\(firstResponseText) 首字=\(firstOutputText) 首内容=\(firstContentText)"
                        )
                        let finish = streamReply.finishReason?.lowercased()
                        let truncated = roundState.abortReason == nil && (finish == "length" || finish == "content_filter")
                        finalizeAdapter(truncated: truncated)
                    } catch {
                        finalizeAdapter(forceCancel: true)
                        streamThrown = error
                    }
                    // 轮末 barrier：等本轮已入队动作全部执行完，再由任务循环统一合并结果（不阻塞主线程/SSE 消费线程）。
                    await taskScope.actionQueue.waitForBarrier()
                    let roundActionCompletedAt = roundLastActionCompletedAt.get() ?? Date()
                    let snap = roundState.snapshot()
                    _ = taskScope.ledger.drain()
                    // 合并动作结果到本轮变量（后续历史/断点/conversation/遥测统一读取）。
                    executedActionCount = snap.executedCount
                    executedActions = snap.executedActions
                    roundActionResults = snap.actionResults
                    roundSafeActionSummaries = snap.safeActionSummaries
                    roundSafeOutcomeSummaries = snap.safeOutcomeSummaries
                    for line in snap.historyLines { history.append(line) }
                    roundVisibleAnswer = snap.visibleAnswer
                    roundDeferredProgressMessage = snap.deferredProgressMessage
                    roundActionDurationMs = snap.actionDurationMs
                    roundContinuationNote = nil
                    for note in snap.continuationNotes { appendContinuationNote(note) }
                    if let stopReason = snap.stopReason {
                        roundReason = stopReason
                        stopRound = true
                    }
                    if let status = snap.taskStatus { taskStatus = status }
                    if let message = snap.finalMessage { finalMessage = message }
                    if let waiting = snap.waitingForUserReason {
                        cp.waitingForUserReason = waiting
                        cp.status = TaskCheckpoint.statusPaused
                        cp.wasPaused = true
                    }
                    if let error = streamThrown {
                        let physicalInterrupted = taskScope.runControl.currentInterruption?.isPhysicalInput == true
                            && token == self.runToken
                            && !self.stopController.shouldStop
                        if physicalInterrupted && (snap.abortReason == nil || snap.abortReason == "userStop") {
                            // 物理输入接管打断本轮：不抛错、不整任务暂停；由轮末转入下一轮等新帧。
                            roundModelRoundTripMs = LocalTelemetrySample.ms(since: modelRoundTripStart)
                            modelElapsedSeconds = Date().timeIntervalSince(modelRoundTripStart)
                            self.workspace.appendAudit(kind: "input", message: "第\(step)轮流式请求因物理输入接管提前中止；已执行动作不重放，待新帧后继续下一轮")
                        } else if let abort = snap.abortReason, abort != "userStop" {
                            // done/blocked/failed/parseError/actionLimit/truncated/deferredDone 是我们主动中止剩余流，属于本轮正常收尾。
                            roundModelRoundTripMs = LocalTelemetrySample.ms(since: modelRoundTripStart)
                            modelElapsedSeconds = Date().timeIntervalSince(modelRoundTripStart)
                            self.workspace.appendAudit(kind: "model", message: "第\(step)轮流式提前中止（\(abort)），已执行动作不重放")
                        } else if let modelError = error as? ModelError, case .streamTimeout(let detail) = modelError, executedActionCount > 0 {
                            // 流式读取空闲/总时长超时且已有动作执行：保留已执行动作，结束本轮抓新截图继续，避免任务卡死或失败。
                            roundModelRoundTripMs = LocalTelemetrySample.ms(since: modelRoundTripStart)
                            modelElapsedSeconds = Date().timeIntervalSince(modelRoundTripStart)
                            let line = "第\(step)轮流式响应超时（\(detail)，已执行 \(executedActionCount) 个动作）：结束本轮并抓取新截图继续"
                            roundActionResults.append(line)
                            roundSafeOutcomeSummaries.append("模型流式响应超时，已执行动作保留，下一轮抓新截图继续")
                            history.append(line)
                            self.workspace.appendAudit(kind: "model", message: line)
                            appendContinuationNote("上一轮模型流式响应超过时长上限被中止（已执行 \(executedActionCount) 个动作），未执行的剩余命令已丢弃。下一轮请先核对最新截图，只输出当前截图能确定的少量必要动作（通常 1~3 条），需要观察变化时及时停止输出、等待下一轮新截图，不要一次输出几十上百条重复动作或长串等待。")
                        } else if token != self.runToken || self.stopController.shouldStop || snap.abortReason == "userStop" {
                            stopRound = true
                            roundReason = "用户停止"
                            taskStatus = TaskCheckpoint.statusStopped
                            self.workspace.appendAudit(kind: "model", message: "第\(step)轮流式请求已取消；已执行动作不重放")
                        } else if physicalInterrupted {
                            roundModelRoundTripMs = LocalTelemetrySample.ms(since: modelRoundTripStart)
                            modelElapsedSeconds = Date().timeIntervalSince(modelRoundTripStart)
                            self.workspace.appendAudit(kind: "input", message: "第\(step)轮流式请求因物理输入接管提前中止；已执行动作不重放，待新帧后继续下一轮")
                        } else if let modelError = error as? ModelError, case .cancelled = modelError {
                            throw modelError
                        } else {
                            throw error
                        }
                    }
                    // 真实帧遥测只写本地审计（本地 OpenAI 兼容接口没有官方 telemetry 服务，不假装已上报）。
                    if !modelTelemetryEmitted {
                        modelTelemetryEmitted = true
                        let telemetry = OfficialFrameTelemetry.live(
                            eventID: "local-\(runRecordID.uuidString)-\(step)",
                            frameID: UInt64(max(0, acquired.sequence)),
                            capturedAt: frame.capturedAt,
                            modelElapsedMs: modelElapsedSeconds * 1000,
                            executedActions: executedActionCount
                        )
                        self.workspace.appendAudit(
                            kind: "model",
                            message: "frameTelemetry（本地记录，未上传官方服务）：event_id=\(telemetry.eventID ?? "-") frame_id=\(telemetry.frameID) input_video_capture_ntp_ms=\(telemetry.inputVideoCaptureNTPMilliseconds) model_elapsed_ms=\(Int((modelElapsedSeconds * 1000).rounded())) executed_actions=\(executedActionCount) finish=\(modelFinishReason ?? "-")"
                        )
                    }
                    let localSample = LocalTelemetrySample(
                        frameID: String(acquired.sequence),
                        turnIndex: step,
                        modelRoundTripMs: roundModelRoundTripMs,
                        frameCaptureMs: roundFrameCaptureMs,
                        actionDurationMs: roundActionDurationMs > 0 ? roundActionDurationMs : nil,
                        actionCount: executedActionCount,
                        executedActionNames: executedActions.map(\.name)
                    )
                    self.recordLocalTelemetry(localSample)
                    // 可恢复解析错误已在 handleStreamEvents 转为反馈；这里不再把单次解析错误升级为整个任务失败。
                    for rendered in snap.commandResults {
                        conversation.appendCommandResult(rendered)
                    }
                    conversation.appendUserObservation(roundObservationText, kind: "round_observation")
                    let roundSummary = ConversationRoundSummary(
                        actions: roundSafeActionSummaries,
                        commandResult: roundSafeOutcomeSummaries.joined(separator: "；"),
                        visibleAnswer: roundVisibleAnswer
                    )
                    conversation.appendRoundSummary(
                        actions: roundSafeActionSummaries,
                        commandResult: roundSafeOutcomeSummaries.joined(separator: "；"),
                        visibleAnswer: roundVisibleAnswer
                    )
                    if let continuationNote = roundContinuationNote {
                        conversation.appendUserObservation(continuationNote, kind: "stream_continuation")
                        self.recordRuntimeHistory(
                            sessionID: historySessionID,
                            taskID: runRecordID,
                            checkpointID: cp.id,
                            role: "user",
                            kind: "stream_continuation",
                            text: continuationNote,
                            metadata: ["step": String(step)]
                        )
                    }
                    if let progress = roundDeferredProgressMessage {
                        let progressText = progress.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isProgress = TaskLoopPolicy.isProgressMessage(progress, task: roundTaskPrompt)
                        let note: String
                        if isProgress {
                            note = "上一轮输出 done「\(progressText.isEmpty ? "(无文本)" : progressText)」只是加载/启动/等待进度，不是任务完成；系统已继续抓取下一轮截图。请继续用 wait/inspect 查看页面，直到任务真正完成或确实需要用户操作；不要把加载页、启动页或登录页当作完成。"
                        } else {
                            note = "上一轮在界面动作后输出 done「\(progressText.isEmpty ? "(无文本)" : progressText)」，系统未将其视为完成；现已继续抓取本轮新截图。必须先核对当前截图中的实际结果，确认确实完成后才能在后续轮输出 done；加载中、启动中或登录页不能当作完成。"
                        }
                        conversation.appendUserObservation(note, kind: "verification_required")
                        self.recordRuntimeHistory(
                            sessionID: historySessionID,
                            taskID: runRecordID,
                            checkpointID: cp.id,
                            role: "user",
                            kind: "verification_required",
                            text: note,
                            metadata: ["step": String(step)]
                        )
                    }
                    self.recordRuntimeHistory(
                        sessionID: historySessionID,
                        taskID: runRecordID,
                        checkpointID: cp.id,
                        role: "assistant",
                        kind: "round_summary",
                        text: roundSummary.render(),
                        metadata: ["step": String(step)]
                    )
                    try? self.localStore?.bindHistorySession(sessionID: historySessionID, taskID: runRecordID, checkpointID: cp.id, status: cp.status)
                    previousRoundActions = executedActions
                    if let axObserver, !effectiveDryRun {
                        let events = axObserver.events(since: axBaseline)
                        let kinds = Array(Set(events.map { $0.kind.rawValue })).sorted().joined(separator: ",")
                        self.workspace.appendAudit(kind: "ax", message: "第\(step)轮后 AX 变化（非阻塞）：events=\(events.count) kinds=[\(kinds)]")
                    }
                    if reasoningCharacters > 0 {
                        self.workspace.appendAudit(kind: "model", message: "第\(step)轮模型思考字段字符数（不展示原文）：\(reasoningCharacters)")
                    }
                    if !modelReplyContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let diagnosticSecrets = [config.apiKey].compactMap { $0 }.filter { !$0.isEmpty }
                        let sanitizedCommandLog = cp.appendRawCommandLog(
                            step: step,
                            rawContent: modelReplyContent,
                            secrets: diagnosticSecrets
                        )
                        if !sanitizedCommandLog.isEmpty {
                            self.workspace.appendAudit(
                                kind: "model",
                                message: "第\(step)轮原始命令（本地诊断，脱敏截断，最多 \(LocalRawCommandLog.defaultMaxChars) 字符）：\(LocalRawCommandLog.singleLine(sanitizedCommandLog))"
                            )
                        }
                    }
                    cp.conversation = conversation.entries
                    stepsDone = step
                    cp.step = step
                    cp.nextStep = step + 1
                    cp.history = Array(history.entries.suffix(40))
                    cp.conversation = conversation.entries
                    self.syncPendingSteering(into: &cp)
                    cp.linkedNoteIDs = self.workspace.taskNoteIDs(taskID: runRecordID)
                    cp.updatedAt = Date()
                    self.checkpointStore.save(cp)
                    self.updateQueueProgress(queueItemID, steps: cp.step, checkpointID: cp.id)
                    // P2-6 / ADR-5：出现未执行原文预览（含 done 后尾随文字）时暂停并保留可恢复断点，保证「格式纠错重试」可用。
                    if finalUnexecutedPreview != nil {
                        stopRound = true
                        roundReason = "等待格式纠错"
                        taskStatus = TaskCheckpoint.statusPaused
                    }
                    if stopRound {
                        _ = taskScope.releaseAllHeldInputs()
                        endReason = roundReason ?? "对话已结束"
                        switch endReason {
                        case "模型完成": taskStatus = "completed"
                        case "等待用户处理", "模型未按 done 协议回复", "模型流式响应超时，已暂停", "等待格式纠错":
                            taskStatus = TaskCheckpoint.statusPaused
                        case "安全阻断": taskStatus = "blocked"
                        case "动作失败", "模型输出解析失败": taskStatus = "failed"
                        default: taskStatus = "stopped"
                        }
                        break
                    }
                    // 物理输入接管打断本轮：不整任务暂停；跳过画面等待，下一轮开头先等打断后的新帧并携带 User input 提示。
                    if taskScope.runControl.currentInterruption?.isPhysicalInput == true {
                        pendingFrame = nil
                        minSequenceForNextFrame = nil
                        minTimestampForNextFrame = nil
                        self.workspace.appendAudit(kind: "input", message: "第\(step)轮因物理输入接管结束，跳过画面等待直接进入下一轮（先等打断后的新帧）")
                        self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "物理输入接管，等待新帧后继续…")
                        continue
                    }
                    if step >= maxSteps {
                        endReason = "达到最大轮数"
                        taskStatus = TaskCheckpoint.statusMaxSteps
                        break
                    }
                    if effectiveDryRun { continue }
                    let waitPlan = TaskLoopPolicy.frameWaitPlan(for: executedActions, maxSteps: maxSteps)
                    if !waitPlan.shouldWait {
                        // 纯等待/只读/笔记/批注等不改变目标界面：不阻塞等画面，下一轮直接取新鲜帧。
                        self.workspace.appendAudit(kind: "capture", message: "第\(step)轮动作无需等待界面变化，跳过帧等待直接进入下一轮")
                        pendingFrame = nil
                        if TaskLoopPolicy.requiresNewerFrameAfterSkipFrameWait(for: executedActions) {
                            minSequenceForNextFrame = await frameSampler.currentStreamSequence()
                            minTimestampForNextFrame = roundActionCompletedAt
                        }
                        self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "准备下一轮…")
                        continue
                    }
                    self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "等待新画面…")
                    if !self.pauseController.waitIfPaused(shouldStop: { self.stopController.shouldStop }) {
                        endReason = "用户停止"; taskStatus = "stopped"; break
                    }
                    let outcome = await frameSampler.waitForFrameChange(
                        after: acquired,
                        timeout: waitPlan.timeout,
                        settle: waitPlan.settle,
                        minTimestamp: roundActionCompletedAt,
                        interruptCheck: {
                            self.steeringQueue.hasPending || self.stopController.shouldStop || token != self.runToken || taskScope.runControl.isInterrupted
                        }
                    )
                    if case .interrupted = outcome {
                        // 新 steering / 停止到达：不空等 2 秒，立即进入下一轮在模型调用前消费；停止直接退出。
                        if token != self.runToken || self.stopController.shouldStop {
                            endReason = "用户停止"
                            taskStatus = "stopped"
                            break
                        }
                        continue
                    }
                    switch outcome {
                    case .changed(let next):
                        consecutiveUnchangedRounds = 0
                        pendingFrame = next
                    case .unchanged(let latest):
                        consecutiveUnchangedRounds += 1
                        let progressWaitActive = roundDeferredProgressMessage.map {
                            TaskLoopPolicy.isProgressMessage($0, task: roundTaskPrompt)
                        } ?? false
                        let detail = latest.map { "source=\($0.source.rawValue) seq=\($0.sequence) diff=\(String(format: "%.2f", $0.changeDifference))" } ?? "none"
                        let reason = progressWaitActive ? "加载/等待进度中，画面暂未变化" : "画面暂时无变化"
                        self.workspace.appendAudit(kind: "capture", message: "第\(step)轮后\(reason)（\(detail)；连续 \(consecutiveUnchangedRounds) 轮），保留最新帧并继续下一轮")
                        pendingFrame = latest
                        continue
                    case .failed(let reason):
                        self.workspace.appendAudit(kind: "capture", message: "第\(step)轮后等待新帧失败：\(reason)，下一轮重新抓取画面继续")
                        pendingFrame = nil
                        continue
                    case .interrupted:
                        continue
                    }
                    if pendingFrame == nil { break }
                }
                }
            } catch let error as CaptureError {
                taskScope.actionQueue.discardPending()
                _ = taskScope.releaseAllHeldInputs()
                finalMessage = error.localizedDescription
                endReason = "抓屏失败"
                taskStatus = TaskCheckpoint.statusFailed
            } catch {
                taskScope.actionQueue.discardPending()
                _ = taskScope.releaseAllHeldInputs()
                if self.stopController.shouldStop || token != self.runToken {
                    finalMessage = ""
                    endReason = "用户停止"
                    taskStatus = TaskCheckpoint.statusStopped
                } else if case ModelError.cancelled = error {
                    finalMessage = ""
                    endReason = "已取消"
                    taskStatus = TaskCheckpoint.statusStopped
                } else if let pauseMessage = TaskFailurePresentation.gracefulPauseMessage(for: error) {
                    finalMessage = pauseMessage
                    endReason = "模型未返回正文，已暂停"
                    taskStatus = TaskCheckpoint.statusPaused
                } else {
                    finalMessage = error.localizedDescription
                    endReason = "出错"
                    taskStatus = TaskCheckpoint.statusFailed
                }
            }
            if let axObserver {
                let axSummary = axObserver.recentSummary(maxEvents: 5, maxChars: 360)
                axObserver.stop()
                self.workspace.appendAudit(kind: "ax", message: "AX 观察器结束：\(axSummary)")
            }
            await frameSampler.stop()
            self.workspace.appendAudit(kind: "capture", message: "连续采集结束：流式帧 \(streamFramesUsed)，回退单帧 \(fallbackFramesUsed)")

            if snapshot.saveTaskRecordings && snapshot.recordAfterTaskEnds {
                self.recorder.stopAfterTask(trailingSeconds: snapshot.recordingTrailingSeconds)
            } else {
                self.recorder.stopNow()
            }
            let finalStopSource = self.stopController.stopSource
            if taskStatus == TaskCheckpoint.statusStopped, endReason == "用户停止" {
                self.appendStopAudit("任务停止 source=\(finalStopSource?.rawValue ?? "unknown")")
            }
            self.workspace.updateTask(id: runRecordID) { task in
                task.status = taskStatus
                task.steps = stepsDone
                task.summary = finalMessage.isEmpty ? endReason : finalMessage
                task.maxSteps = maxSteps
            }
            // 运行中最后一刻到达的补充指令：原子取出，任务正常完成/达上限时追加为后续任务（不吞掉）；其它状态随断点保留。
            let leftoverItems = self.takePendingSteeringItems()
            let canFollowUp = !leftoverItems.isEmpty && (taskStatus == TaskCheckpoint.statusCompleted || taskStatus == TaskCheckpoint.statusMaxSteps)
            var followUpPrompt: String?
            var followUpOrigin: SpeechTaskOrigin = activeOrigin
            if canFollowUp {
                var base = prompt
                if !finalMessage.isEmpty { base += "\n\n上一轮结果：\(finalMessage)" }
                let injection = SteeringInjection.build(items: leftoverItems, basePrompt: base)
                followUpPrompt = injection.prompt
                if injection.hasVoiceOrigin { followUpOrigin = .voice }
                self.workspace.appendAudit(kind: "steering", message: "任务结束前收到补充指令，追加为后续任务（\(leftoverItems.count) 条）")
            }
            // P1-1：完成任务会在下方删除断点，先复制最终 conversation 到内存供 e2e 钩子读取。
            self.e2eLastFinalConversation.set(conversation.entries)
            // 完成：删除断点；停止/出错/安全阻断/达到上限/画面暂停：保留可恢复断点。
            var finalCheckpoint: TaskCheckpoint?
            if followUpPrompt != nil {
                self.checkpointStore.remove(forTaskID: runRecordID)
                finalCheckpoint = nil
            } else if taskStatus == TaskCheckpoint.statusCompleted {
                self.checkpointStore.remove(forTaskID: runRecordID)
            } else {
                cp.step = max(0, stepsDone)
                cp.nextStep = cp.step + 1
                cp.totalSteps = maxSteps
                cp.history = Array(history.entries.suffix(40))
                cp.conversation = conversation.entries
                // 已被取出的 steering 全部写入断点（队列在取出后已清空，避免新到的补充被误清）。
                cp.pendingSteeringItems = leftoverItems
                cp.pendingSteering = leftoverItems.last?.text
                cp.linkedNoteIDs = self.workspace.taskNoteIDs(taskID: runRecordID)
                cp.status = taskStatus
                cp.wasPaused = taskStatus == TaskCheckpoint.statusPaused
                cp.updatedAt = Date()
                self.checkpointStore.save(cp)
                finalCheckpoint = cp
            }
            let finalCheckpointID = finalCheckpoint?.id ?? cp.id
            var taskEndMetadata = ["status": taskStatus, "step": String(stepsDone)]
            if let finalStopSource {
                taskEndMetadata["stop_source"] = finalStopSource.rawValue
            }
            self.recordRuntimeHistory(
                sessionID: historySessionID,
                taskID: runRecordID,
                checkpointID: finalCheckpointID,
                role: "assistant",
                kind: "task_end",
                text: "任务结束（\(endReason)）：" + (finalMessage.isEmpty ? "无可见回答" : self.safeHistorySummary(finalMessage, maxChars: 240)),
                metadata: taskEndMetadata
            )
            try? self.localStore?.bindHistorySession(sessionID: historySessionID, taskID: runRecordID, checkpointID: finalCheckpointID, status: taskStatus)
            self.persistReplyAttachmentIfNeeded(finalMessage: finalMessage, taskID: runRecordID)
            // 物理输入监听默认常驻（应用退出时 stop），任务结束不再关闭，保证下一次任务起始即可接管。
            self.workspace.appendAudit(kind: "task", message: "结束（\(endReason)）：\(finalMessage.isEmpty ? prompt : finalMessage)")
            // TTS：只播报关键回复；后续任务将接续时先不播上一轮结果。
            if followUpPrompt == nil, let event = SpeechEventClassifier.classify(taskStatus: taskStatus, finalMessage: finalMessage), token == self.runToken {
                let priority: SpeechPriority = (event == .blocked || event == .safetyReview) ? .high : .normal
                let speechOrigin = activeOrigin
                let result = self.speechOutput.requestSpeech(text: finalMessage, origin: speechOrigin, event: event, priority: priority)
                self.workspace.appendAudit(kind: "speech", message: "request event=\(event.rawValue) origin=\(speechOrigin.rawValue) result=\(result)")
            }
            let elapsedText = endReason
            let finalFollowUpPrompt = followUpPrompt
            let finalFollowUpOrigin = followUpOrigin
            let finalWaitingBaseline = (finalCheckpoint?.isWaitingForUser == true) ? lastFrameFingerprint : nil
            DispatchQueue.main.async {
                guard self.runToken == token else {
                    // 旧任务收尾晚于新任务启动：只刷新历史，不覆盖当前运行状态。
                    self.auxiliaries.refreshHistory()
                    return
                }
                self.running = false
                self.runTask = nil
                self.currentTaskID = nil
                self.recoveryCheckpoint = finalCheckpoint
                self.roundUnexecutedPreview = finalUnexecutedPreview
                self.roundUnexecutedPreviewRetryAvailable = finalUnexecutedPreview != nil && finalCheckpoint != nil
                if let finalUnexecutedPreview {
                    self.lastUnexecutedPreview = finalUnexecutedPreview
                }
                self.lastVisibleAnswer = finalVisibleAnswer
                self.lastTaskStatus = taskStatus
                self.lastTaskEndReason = elapsedText
                self.lastTaskFinalMessage = finalMessage
                self.pauseController.reset()
                self.stopController.reset()
                let activationID = self.takePendingActivation()
                let wasDismissed = self.consumePendingDismiss(for: queueItemID)
                let wasSwitched = activationID != nil
                self.finalizeQueueRun(
                    qid: queueItemID,
                    taskStatus: taskStatus,
                    endReason: elapsedText,
                    finalMessage: finalMessage,
                    checkpoint: finalCheckpoint,
                    switched: wasSwitched,
                    dismissed: wasDismissed
                )
                self.updateSendButtonState()
                self.stylePauseButton()
                self.styleStopButton()
                let recoverable = finalCheckpoint != nil
                let waitingForUser = finalCheckpoint?.isWaitingForUser == true
                let color: NSColor = taskStatus == "completed" ? .systemGreen : ((taskStatus == "stopped" || taskStatus == TaskCheckpoint.statusPaused || taskStatus == TaskCheckpoint.statusMaxSteps) ? .systemOrange : .systemRed)
                var label = waitingForUser ? "等待您处理" : TaskEndPresentation.statusLabel(for: taskStatus, endReason: elapsedText)
                var hint = waitingForUser
                    ? "主任务已保存断点 · \(finalMessage.isEmpty ? prompt : finalMessage) · 处理后发送「继续」或点恢复，屏幕变化也会自动继续"
                    : "\(elapsedText) · \(finalMessage.isEmpty ? prompt : finalMessage)"
                if recoverable && !waitingForUser { hint += " · 可在历史记录中恢复" }
                if let preview = finalUnexecutedPreview {
                    if taskStatus == TaskCheckpoint.statusCompleted {
                        hint = "\(elapsedText) · 另有未执行原文预览（仅展示，不会执行）"
                    } else {
                        hint = "未执行原文预览 · 仅展示，不会执行 · 可点击「格式纠错重试」或继续"
                    }
                }
                // 收尾竞态：任务刚结束、主线程还没清理时到达的语音/文字补充，不能丢。
                let lateItems = self.steeringQueue.takeAll()
                var nextFollowPrompt = finalFollowUpPrompt
                var nextFollowOrigin = finalFollowUpOrigin
                if !lateItems.isEmpty {
                    if nextFollowPrompt != nil || taskStatus == TaskCheckpoint.statusCompleted || taskStatus == TaskCheckpoint.statusMaxSteps {
                        let base: String
                        if let existing = nextFollowPrompt {
                            base = existing
                        } else {
                            base = prompt + (finalMessage.isEmpty ? "" : "\n\n上一轮结果：\(finalMessage)")
                        }
                        let injection = SteeringInjection.build(items: lateItems, basePrompt: base)
                        nextFollowPrompt = injection.prompt
                        if injection.hasVoiceOrigin { nextFollowOrigin = .voice }
                        self.workspace.appendAudit(kind: "steering", message: "任务收尾期间收到补充指令，追加为后续任务（\(lateItems.count) 条）")
                        if taskStatus == TaskCheckpoint.statusCompleted || taskStatus == TaskCheckpoint.statusMaxSteps {
                            self.checkpointStore.remove(forTaskID: runRecordID)
                            self.recoveryCheckpoint = nil
                        }
                    } else if var lateCP = self.checkpointStore.load(forTaskID: runRecordID) ?? finalCheckpoint {
                        lateCP.pendingSteeringItems = lateItems
                        lateCP.pendingSteering = lateItems.last?.text
                        lateCP.updatedAt = Date()
                        self.checkpointStore.save(lateCP)
                        self.recoveryCheckpoint = lateCP
                    }
                }
                if nextFollowPrompt != nil { hint = "继续处理你的补充指令…" }
                if waitingForUser && activationID == nil && nextFollowPrompt == nil {
                    let waitingID = self.recoveryCheckpoint?.id ?? finalCheckpoint?.id
                    if let waitingID, let baseline = finalWaitingBaseline {
                        self.startWaitingUserAutoResume(checkpointID: waitingID, baseline: baseline, request: selectionRequest)
                    }
                } else {
                    self.cancelWaitingUserAutoResume()
                }
                self.replyText = TaskEndPresentation.replyText(
                    finalMessage: finalMessage,
                    taskStatus: taskStatus,
                    statusLabel: label
                )
                self.replyIsError = TaskEndPresentation.isErrorReply(for: taskStatus)
                self.setStatus(label, color: color, hint: hint)
                self.auxiliaries.refreshHistory()
                let stopSourceSuffix: String
                if taskStatus == TaskCheckpoint.statusStopped, let finalStopSource {
                    stopSourceSuffix = " stop_source=\(finalStopSource.rawValue)"
                } else {
                    stopSourceSuffix = ""
                }
                self.workspace.appendAudit(kind: "ui", message: "任务结束状态=\(taskStatus) reason=\(elapsedText)\(stopSourceSuffix)")
                if let activationID {
                    self.workspace.appendAudit(kind: "queue", message: "切换到队列任务（上一任务已保留断点）")
                    self.startQueuedTask(id: activationID)
                } else if let nextFollowPrompt {
                    self.startTask(prompt: nextFollowPrompt, dryRun: effectiveDryRun, origin: nextFollowOrigin)
                } else {
                    self.setCurrentSpeechOrigin(.text)
                    if taskStatus == TaskCheckpoint.statusCompleted && !wasDismissed {
                        self.startNextQueuedIfNeeded()
                    }
                }
            }
        }
    }

    // MARK: - 确认气泡（ConfirmationProviding）

    func confirm(action: Action, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        confirm(action: action, title: "Guardian 安全复核", reason: reason, timeoutSeconds: timeoutSeconds)
    }

    func confirm(action: Action, title: String, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        if Thread.isMainThread {
            return .cancel("确认入口不能运行在主线程")
        }
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var result: ConfirmationResult = .cancel("未确认") }
        let box = Box()
        let timeout = max(1, timeoutSeconds)
        DispatchQueue.main.async { [weak self] in
            self?.presentConfirmation(action: action, title: title, reason: reason, timeout: timeout) { result in
                box.result = result
                semaphore.signal()
            }
        }
        if semaphore.wait(timeout: .now() + timeout + 3) == .timedOut {
            DispatchQueue.main.async { [weak self] in
                self?.finishConfirmation(.cancel("确认超时"))
            }
            return .cancel("确认超时")
        }
        return box.result
    }

    /// 真正取消等待中的确认面板（模型 cancelConfirmation 或外部安全取消调用）。
    @discardableResult
    func cancelPendingConfirmation(reason: String) -> Bool {
        if Thread.isMainThread {
            guard confirmCompletion != nil else { return false }
            finishConfirmation(.cancel(reason))
            return true
        }
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var cancelled = false }
        let box = Box()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.confirmCompletion != nil else {
                semaphore.signal()
                return
            }
            self.finishConfirmation(.cancel(reason))
            box.cancelled = true
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 1) == .timedOut {
            return false
        }
        return box.cancelled
    }

    private func setupConfirmationPanelIfNeeded() -> ConfirmPanel {
        if let confirmPanel { return confirmPanel }
        let glass = ConfirmPanel(size: NSSize(width: 470, height: 250), level: .statusBar)
        // 确保确认气泡跨空间/全屏可见，且不随桌面切换移动。
        glass.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        glass.hidesOnDeactivate = false
        glass.onEscape = { [weak self] in self?.finishConfirmation(.cancel("Esc 取消")) }
        confirmPanel = glass
        let backdrop = glass.installBackdrop(cornerRadius: 24)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -16)
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 10
        header.alignment = .centerY
        let icon = UIHelpers.iconButton(symbol: "lock.shield.fill", tooltip: "", target: nil, action: nil)
        icon.contentTintColor = UITheme.accentCyan
        let title = UIHelpers.label("Guardian 安全复核", size: 14, weight: .semibold, color: .labelColor)
        confirmTitleLabel = title
        header.addArrangedSubview(icon)
        header.addArrangedSubview(title)
        stack.addArrangedSubview(header)

        let actionLabel = NSTextField(wrappingLabelWithString: "")
        actionLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        actionLabel.textColor = .labelColor
        actionLabel.maximumNumberOfLines = 4
        actionLabel.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(actionLabel)
        confirmActionLabel = actionLabel

        let reasonLabel = NSTextField(wrappingLabelWithString: "")
        reasonLabel.font = .systemFont(ofSize: 12)
        reasonLabel.textColor = .secondaryLabelColor
        reasonLabel.maximumNumberOfLines = 3
        reasonLabel.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(reasonLabel)
        confirmReasonLabel = reasonLabel

        let countdownLabel = UIHelpers.label("", size: 12, weight: .semibold, color: .systemOrange)
        stack.addArrangedSubview(countdownLabel)
        confirmCountdownLabel = countdownLabel

        let progress = NSProgressIndicator()
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 100
        progress.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(progress)
        progress.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        confirmProgress = progress

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.alignment = .centerY
        let touchID = UIHelpers.pillButton(title: "Touch ID", symbol: "touchid", target: self, action: #selector(confirmTouchIDClicked))
        let cancel = UIHelpers.pillButton(title: "取消（Esc）", target: self, action: #selector(confirmCancelClicked))
        let allow = UIHelpers.pillButton(title: "允许一次", symbol: "checkmark", target: self, action: #selector(confirmAllowClicked), accent: true)
        confirmTouchIDButton = touchID
        confirmCancelButton = cancel
        confirmAllowButton = allow
        buttons.addArrangedSubview(touchID)
        buttons.addArrangedSubview(UIHelpers.spacer())
        buttons.addArrangedSubview(cancel)
        buttons.addArrangedSubview(allow)
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return glass
    }

    private func presentConfirmation(
        action: Action,
        title: String,
        reason: String,
        timeout: TimeInterval,
        timeoutText: String = "确认超时",
        completion: @escaping (ConfirmationResult) -> Void
    ) {
        // 防重复弹窗：同一时刻只保留一个确认气泡；已有确认等待时不再覆盖完成回调，也不叠弹第二个。
        if confirmCompletion != nil {
            completion(.cancel("已有确认等待中，未重复弹窗"))
            return
        }
        // Guardian 审批期间立即停播并抑制新播报，避免与确认气泡/Touch ID 干扰。
        speechOutput.setApprovalActive(true)
        let panel = setupConfirmationPanelIfNeeded()
        confirmCompletion = completion
        confirmTimeoutText = timeoutText
        confirmTitleLabel?.stringValue = title
        confirmActionLabel?.stringValue = action.summary
        confirmReasonLabel?.stringValue = reason
        confirmDeadline = Date().addingTimeInterval(timeout)
        confirmCountdownLabel?.stringValue = "剩余 \(Int(timeout)) 秒 · 允许一次即可执行（超时自动拒绝）"
        confirmProgress?.doubleValue = 100
        confirmAllowButton?.isEnabled = true
        confirmCancelButton?.isEnabled = true
        let touchAvailable = settings.useTouchID && TouchIDAuthorizer.availability().available
        confirmTouchIDButton?.isHidden = !touchAvailable
        touchIDInFlight = false

        positionConfirmPanel(panel)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        panel.onEscape = { [weak self] in self?.finishConfirmation(.cancel("Esc 取消")) }
        if let monitor = confirmEscapeMonitor {
            NSEvent.removeMonitor(monitor)
        }
        confirmEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.finishConfirmation(.cancel("Esc 取消"))
                return nil
            }
            return event
        }
        confirmTimer?.invalidate()
        confirmTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tickConfirmation()
        }
        RunLoop.main.add(confirmTimer!, forMode: .common)
        if touchAvailable {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.confirmCompletion != nil, self.settings.useTouchID, !self.touchIDInFlight else { return }
                self.promptTouchID()
            }
        }
    }

    private func positionConfirmPanel(_ panel: NSPanel) {
        // 优先放在 Composer 所在屏幕（多显示器时不能依赖 NSScreen.main），居中偏上。
        let screen = self.panel?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let preferredY = visible.midY - size.height / 2 + 60
        let minY = visible.minY + 12
        let maxY = visible.maxY - size.height - 12
        let y = Swift.min(Swift.max(preferredY, minY), Swift.max(minY, maxY))
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: y
        ))
    }

    private func tickConfirmation() {
        guard let deadline = confirmDeadline, confirmCompletion != nil else { return }
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 {
            finishConfirmation(.cancel(confirmTimeoutText))
            return
        }
        let total = max(0.1, settings.confirmationTimeoutSeconds)
        confirmCountdownLabel?.stringValue = "剩余 \(Int(ceil(remaining))) 秒 · 允许一次即可执行（超时自动拒绝）"
        confirmProgress?.doubleValue = max(0, min(100, remaining / total * 100))
    }

    private func promptTouchID() {
        guard confirmCompletion != nil, !touchIDInFlight else { return }
        touchIDInFlight = true
        confirmReasonLabel?.stringValue = "等待 Touch ID…"
        TouchIDAuthorizer.authenticate(reason: "允许 Skydive RE 执行此操作") { [weak self] ok, message in
            guard let self else { return }
            self.touchIDInFlight = false
            if ok {
                self.finishConfirmation(.allowOnce)
            } else if self.confirmCompletion != nil {
                self.confirmReasonLabel?.stringValue = "Touch ID 验证失败：\(message)"
            }
        }
    }

    @objc private func confirmAllowClicked() {
        finishConfirmation(.allowOnce)
    }

    @objc private func confirmCancelClicked() {
        finishConfirmation(.cancel("用户取消"))
    }

    @objc private func confirmTouchIDClicked() {
        promptTouchID()
    }

    private func finishConfirmation(_ result: ConfirmationResult) {
        guard let completion = confirmCompletion else {
            confirmPanel?.orderOut(nil)
            return
        }
        speechOutput.setApprovalActive(false)
        confirmCompletion = nil
        confirmTimer?.invalidate()
        confirmTimer = nil
        confirmDeadline = nil
        if let monitor = confirmEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            confirmEscapeMonitor = nil
        }
        confirmPanel?.orderOut(nil)
        completion(result)
    }

    /// ConfirmationBroker 取消/超时后仅收起面板，不重复触发 completion（结果已由 broker 结算）。
    private func dismissConfirmationPanel() {
        guard confirmCompletion != nil else {
            confirmPanel?.orderOut(nil)
            return
        }
        speechOutput.setApprovalActive(false)
        confirmCompletion = nil
        confirmTimer?.invalidate()
        confirmTimer = nil
        confirmDeadline = nil
        if let monitor = confirmEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            confirmEscapeMonitor = nil
        }
        confirmPanel?.orderOut(nil)
    }

    private func presentBrokerConfirmation(request: ConfirmationRequest, completion: @escaping (ConfirmationResult) -> Void) {
        presentConfirmation(
            action: request.action,
            title: request.title,
            reason: request.reason,
            timeout: request.timeoutSeconds,
            timeoutText: "确认超时（\(request.timeoutNumberText)s）",
            completion: completion
        )
    }
}
