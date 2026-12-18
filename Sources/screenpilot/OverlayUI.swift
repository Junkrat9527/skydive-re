import Foundation
import AppKit
import AVFoundation
import ScreenPilotCore
import QuartzCore

/// 速度档位胶囊（自绘 gauge + 名称），点击循环切换。
final class SpeedPillControl: NSControl {
    private let gauge = SpeedGaugeView()
    private let label = NSTextField(labelWithString: "")
    var speed: ModelSpeed = .high {
        didSet {
            gauge.level = speed.gaugeLevel
            label.stringValue = speed.displayName
            toolTip = "模型速度：\(speed.displayName)"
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
        toolTip = "推理档位：\(reasoning.chineseDisplayName)。点击切换；默认不发送额外参数。"
        setAccessibilityLabel("推理档位：\(reasoning.chineseDisplayName)")
    }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
}

/// 阶段九 Composer 面板（Esc 由 GlassPanel.onEscape 统一处理）。
final class ConfirmPanel: GlassPanel {}

/// 悬浮 Composer 控制器：borderless 圆角玻璃、蓝青花瓣标记、状态胶囊、语音波形、确认气泡、菜单栏。
final class OverlayController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSTextFieldDelegate, NSTextViewDelegate, ConfirmationProviding {
    let settingsStore: SettingsStore
    let workspace: WorkspaceStore
    let pauseController = PauseController()
    let recorder = ScreenRecorder()
    let stopController = StopController()
    let checkpointStore: TaskCheckpointStore
    let physicalInputMonitor = PhysicalInputMonitor()
    /// 当前运行任务对应的 Workspace TaskRecord id（用于笔记关联/断点保存）。
    var currentTaskID: UUID?

    var settings: ScreenPilotSettings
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
            onStopTask: { [weak self] in self?.stopCurrentTask() },
            onResumeTask: { [weak self] taskID in self?.resumeTaskFromHistory(taskID: taskID) },
            currentTaskIDProvider: { [weak self] in
                guard let self else { return nil }
                return self.currentTaskID ?? self.workspace.tasks().first?.id
            }
        )
        return manager
    }()

    override init() {
        let store = SettingsStore()
        let loadedSettings = store.settings
        self.settingsStore = store
        self.workspace = WorkspaceStore(notesDirectory: loadedSettings.effectiveNotesDirectory)
        self.checkpointStore = self.workspace.checkpointStore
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
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        stopController.requestStop()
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
            button.toolTip = "ScreenPilot 菜单栏"
            button.setAccessibilityLabel("ScreenPilot 菜单栏")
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
        let menu = NSMenu(title: "ScreenPilot")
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
        case .stopTask: stopCurrentTask()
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
            stopCurrentTask()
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
        let maxContentHeight = ComposerMetrics.panelHeight(
            forText: "",
            expanded: true,
            showsFlower: true,
            showsStep: true,
            showsReply: true
        ) + ComposerMetrics.maxGrowth
        glass.contentMaxSize = NSSize(width: ComposerMetrics.expandedWidth, height: maxContentHeight)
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
            fontSize: 13,
            weight: .medium,
            horizontalPadding: 16,
            textColor: UITheme.isDark ? .white : .labelColor
        )
        stepPill.translatesAutoresizingMaskIntoConstraints = true
        stepPill.isHidden = true
        stepPill.setAccessibilityLabel("当前执行步骤")
        root.addSubview(stepPill)

        // 独立黑色回复气泡（可显示红字），不撑成大卡片。
        replyBubble = PillLabelView(
            style: .reply,
            fontSize: 14,
            weight: .semibold,
            horizontalPadding: 18,
            textColor: .white
        )
        replyBubble.translatesAutoresizingMaskIntoConstraints = true
        replyBubble.isHidden = true
        replyBubble.setAccessibilityLabel("回复")
        root.addSubview(replyBubble)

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

        let title = UIHelpers.label("ScreenPilot", size: 14, weight: .semibold, color: .labelColor)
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
              let stepPill, let replyBubble else { return }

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
            let stepWidth = max(120, stepPill.fittedWidth(maxWidth: min(360, max(ComposerMetrics.width, width - 32))))
            stepPill.frame = NSRect(x: round((width - stepWidth) / 2), y: y, width: stepWidth, height: ComposerMetrics.secondaryHeight)
            y += ComposerMetrics.secondaryHeight
        } else {
            stepPill.frame = .zero
        }

        if !replyBubble.isHidden {
            y += ComposerMetrics.replyGap
            let replyWidth = max(160, replyBubble.fittedWidth(maxWidth: min(460, max(ComposerMetrics.width, width - 32))))
            replyBubble.frame = NSRect(x: round((width - replyWidth) / 2), y: y, width: replyWidth, height: ComposerMetrics.replyHeight)
            y += ComposerMetrics.replyHeight
        } else {
            replyBubble.frame = .zero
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

    /// 计算并应用面板尺寸；扩大/缩小时保持顶部边缘不动（顶部居中）。
    private func applyComposerSize(preserveTop: Bool) {
        guard let panel else { return }
        let size = ComposerMetrics.panelSize(
            forText: composerText,
            expanded: isComposerExpanded,
            showsFlower: showsStatusStack,
            showsStep: showsStepPill,
            showsReply: showsReplyBubble
        )
        let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        let centerX = visible?.midX ?? panel.frame.midX
        let target = NSRect(
            x: round(centerX - size.width / 2),
            y: panel.frame.maxY - size.height,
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

    @objc private func capsuleBackgroundClicked() {
        focusComposerInput()
    }

    @objc private func primaryStopClicked() {
        if running {
            stopCurrentTask()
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
        let size = ComposerMetrics.panelSize(
            forText: composerText,
            expanded: isComposerExpanded,
            showsFlower: showsStatusStack,
            showsStep: showsStepPill,
            showsReply: showsReplyBubble
        )
        let x = round(visible.midX - size.width / 2)
        let y = visible.maxY - CGFloat(settings.composerTopOffset) - size.height
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        layoutComposer()
    }

    /// 兜底：紧凑胶囊宽度固定 292（展开「更多」时 520）；高度只随多行文本/状态栈/步骤/回复在限制内变化，任何长状态/错误文本都不得撑大窗口。
    private func enforceComposerSize() {
        guard let panel else { return }
        let size = ComposerMetrics.panelSize(
            forText: composerText,
            expanded: isComposerExpanded,
            showsFlower: showsStatusStack,
            showsStep: showsStepPill,
            showsReply: showsReplyBubble
        )
        var frame = panel.frame
        frame.size = size
        frame.origin.y = panel.frame.maxY - size.height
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
            stopCurrentTask()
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
                stopHotKey = GlobalHotKey(keyCode: stop.keyCode, modifiers: stop.modifiers) { [weak self] in self?.stopCurrentTask() }
            }
        } else {
            stopHotKey?.unregister()
            stopHotKey = nil
        }
    }

    private func setupPhysicalInputMonitor() {
        physicalInputMonitor.onPhysicalInput = { [weak self] kind in
            UIHelpers.runOnMain {
                guard let self else { return }
                let shouldPause = PhysicalInputPauseDecision.shouldPause(
                    running: self.running,
                    pauseOnPhysicalInput: self.settings.pauseOnPhysicalInput,
                    voiceActive: self.isVoiceSessionActive,
                    alreadyPaused: self.pauseController.isPaused,
                    graceUntil: self.physicalInputGraceUntil,
                    now: Date()
                )
                guard shouldPause else { return }
                self.pauseTask()
                self.physicalInputAutoPaused = true
                self.setStatus("Paused", color: .systemOrange, hint: "被用户输入阻止或打断。")
                self.workspace.appendAudit(kind: "input", message: "物理\(kind)输入，自动暂停任务")
            }
        }
        physicalInputMonitor.onStateChange = { [weak self] message in
            UIHelpers.runOnMain {
                self?.workspace.appendAudit(kind: "input", message: message)
            }
        }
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
        guard let prepared = checkpointStore.prepareResume(id: cp.id) else {
            setStatus("Ready", color: .systemOrange, hint: "该断点不可恢复（可能已完成）")
            recoveryCheckpoint = nil
            return
        }
        recoveryCheckpoint = prepared
        setComposerText(prepared.prompt)
        startTask(prompt: prepared.prompt, dryRun: prepared.dryRun, resumeFrom: prepared)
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
        settingsStore.update { $0.modelSpeed = next }
        settings = settingsStore.settings
        speedControl.speed = next
        workspace.appendAudit(kind: "settings", message: "模型速度 -> \(next.displayName)")
        statusHint.stringValue = "模型速度：\(next.displayName)（\(next.limitSummary)）"
        statusHint.toolTip = statusHint.stringValue
    }

    @objc private func cycleReasoning() {
        let next = settings.reasoningEffort.next
        settingsStore.update { $0.reasoningEffort = next }
        settings = settingsStore.settings
        reasoningControl.reasoning = next
        workspace.appendAudit(kind: "settings", message: "推理档位 -> \(next.chineseShortName)")
        let hint = next == .default
            ? "推理档位：默认（不发送 reasoning_effort）"
            : "推理档位：\(next.chineseDisplayName)（请求附带 reasoning_effort=\(next.rawValue)）"
        statusHint.stringValue = hint
        statusHint.toolTip = hint
        enforceComposerSize()
    }

    // MARK: - UI 动作

    @objc private func micClicked() { toggleVoice() }
    @objc private func sendClicked() {
        let trimmed = ComposerInputRules.trimmed(composerText)
        if running && (trimmed.isEmpty || !settings.typeToSkydiveWhileRunning) {
            stopCurrentTask()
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
        stopCurrentTask()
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
            setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "已有任务正在运行。")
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
                self.setStatus("Speak to ScreenPilot", color: UITheme.accentCyan, spinning: true, hint: text)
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
                        self.setStatus("Speak to ScreenPilot", color: UITheme.accentCyan, spinning: true, hint: "说话以向运行中的任务补充指令")
                    } else {
                        self.setStatus("Speak to ScreenPilot", color: UITheme.accentCyan, spinning: true, hint: ComposerStatusPresentation.idlePlaceholder)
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
            // 若刚才被物理输入监听（热键触发）自动暂停，这里立刻恢复，避免语音被 pauseOnPhysicalInput 干扰。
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
            setStatus("Speak to ScreenPilot", color: UITheme.accentCyan, spinning: true, hint: "说话以向运行中的任务补充指令")
        } else {
            setStatus("Speak to ScreenPilot", color: UITheme.accentCyan, spinning: true, hint: ComposerStatusPresentation.idlePlaceholder)
        }
        controller.start(maxDuration: maxDuration)
    }

    // MARK: - 任务执行

    private func stopCurrentTask() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.speechOutput.stop(reason: "task_stop")
            self.stopController.requestStop()
            self.pauseController.requestStop()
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
        UIHelpers.runOnMain {
            self.stylePauseButton()
            self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "运行中")
        }
    }

    private func startTask(prompt: String, dryRun: Bool, resumeFrom: TaskCheckpoint? = nil, origin: SpeechTaskOrigin = .text) {
        let config: AppConfig
        do {
            // 每次任务启动都读取最新设置（含设置窗口保存的模型配置），保存后无需重启即生效。
            config = try AppConfig.load(settings: settingsStore.settings)
        } catch {
            setStatus("Connection error", color: .systemRed, hint: error.localizedDescription)
            workspace.appendAudit(kind: "error", message: error.localizedDescription)
            return
        }
        guard let key = config.apiKey, !key.isEmpty else {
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
        // 保留原有各速度档位的轮数预算；仅 Unlimited 档不设上限，直到任务完成。
        let defaultMaxSteps = effectiveDryRun ? 1 : max(1, snapshot.modelSpeed.defaultMaxSteps)
        let maxSteps: Int
        if effectiveDryRun {
            maxSteps = 1
        } else if snapshot.modelSpeed == .unlimited {
            maxSteps = TaskStepBudget.unlimited
        } else {
            maxSteps = max(1, resumed?.totalSteps ?? defaultMaxSteps)
        }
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
            cp.status = TaskCheckpoint.statusRunning
            cp.wasPaused = false
            syncPendingSteering(into: &cp)
            cp.updatedAt = Date()
            checkpoint = cp
        } else {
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
                dryRun: effectiveDryRun,
                autoSafetyReviewEnabled: snapshot.autoSafetyReviewEnabled,
                safetyReviewStrictness: snapshot.safetyReviewStrictness.rawValue,
                confirmationTimeoutSeconds: snapshot.confirmationTimeoutSeconds,
                status: TaskCheckpoint.statusRunning
            )
        }
        checkpointStore.save(checkpoint)
        let quietPeriodsEnabled = snapshot.clickQuietPeriodMs > 0 || snapshot.pointerQuietPeriodMs > 0 || snapshot.keyboardQuietPeriodMs > 0
        if snapshot.pauseOnPhysicalInput || quietPeriodsEnabled { _ = physicalInputMonitor.start() }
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
        runTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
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
            var stepsDone = max(0, initialCheckpoint.step)
            var pendingFrame: AcquiredFrame?
            var previousRoundActions: [Action] = []
            var taskStatus = "completed"
            var streamFramesUsed = 0
            var fallbackFramesUsed = 0
            let captureSource = ContinuousScreenCapture()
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
                        let selfNote = frontPID == getpid() ? "（当前前台是 ScreenPilot 自身）" : ""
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
            do {
                if startStep <= maxSteps {
                for step in startStep...maxSteps {
                    if token != self.runToken { endReason = "已取消"; taskStatus = "stopped"; break }
                    if !self.pauseController.waitIfPaused(shouldStop: { self.stopController.shouldStop }) {
                        endReason = self.stopController.shouldStop ? "用户停止" : "因安全原因已停止"
                        taskStatus = "stopped"
                        break
                    }
                    self.setStatus("Ready", color: UITheme.accentBlue, spinning: true, hint: TaskStepBudget.progressText(step: step, maxSteps: maxSteps))
                    let acquired: AcquiredFrame
                    if let pending = pendingFrame {
                        acquired = pending
                        pendingFrame = nil
                    } else {
                        let acquisition = TaskLoopPolicy.frameAcquisitionPlan(for: previousRoundActions, config: captureConfig)
                        acquired = try await frameSampler.acquireInitialFrame(maxAge: acquisition.maxAge, timeout: acquisition.timeout)
                    }
                    let frame = acquired.image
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
                    self.setStatus("Waiting", color: UITheme.accentBlue, spinning: true, hint: "\(config.model) · 第\(step)轮 · 等待模型响应…")
                    let mapper = CoordinateMapper(
                        imageWidth: Double(frame.pixelWidth),
                        imageHeight: Double(frame.pixelHeight),
                        screenBounds: frame.displayBounds
                    )
                    let monitor = self.physicalInputMonitor
                    let safetyModelReviewer: SafetyModelReviewing? = snapshot.autoSafetyReviewEnabled
                        ? ModelSafetyReviewAdapter(config: config)
                        : nil
                    let safetyReviewer = ActionSafetyReviewer(
                        config: SafetyReviewConfig(
                            enabled: snapshot.autoSafetyReviewEnabled,
                            strictness: snapshot.safetyReviewStrictness
                        ),
                        modelReviewer: safetyModelReviewer
                    )
                    let executor = InputExecutor(
                        dryRun: effectiveDryRun,
                        safetyGate: SafetyGate(),
                        mapper: mapper,
                        confirmationProvider: self,
                        confirmationTimeout: snapshot.confirmationTimeoutSeconds,
                        config: InputExecutionConfig(settings: snapshot),
                        environment: InputExecutorEnvironment(
                            lastPhysicalInputProvider: { monitor.lastPhysicalInputTimestamp() },
                            cancelProvider: { token != self.runToken || self.stopController.shouldStop },
                            auditLog: { [weak self] line in
                                self?.workspace.appendAudit(kind: "safety", message: line)
                            }
                        ),
                        safetyReviewer: safetyReviewer,
                        notesHandler: WorkspaceNotesActionHandler(workspace: self.workspace, taskID: runRecordID)
                    )
                    var stopRound = false
                    var roundReason: String?
                    let axBaseline = Date().timeIntervalSince1970
                    var streamingParser = StreamingCommandParser()
                    var modelReplyContent = ""
                    var didReceiveModelDelta = false
                    var executedActionCount = 0
                    var executedActions: [Action] = []
                    var roundActionResults: [String] = []
                    var streamAbortReason: String?
                    var streamParseError: String?
                    var reasoningCharacters = 0

                    func recordStreamAbort(_ reason: String, stopReason: String, status: String, message: String? = nil) {
                        streamAbortReason = reason
                        stopRound = true
                        roundReason = stopReason
                        taskStatus = status
                        if let message { finalMessage = message }
                    }

                    func executeStreamedAction(_ action: Action, rawLine: String) -> Bool {
                        if token != self.runToken {
                            recordStreamAbort("userStop", stopReason: "已取消", status: TaskCheckpoint.statusStopped)
                            return true
                        }
                        if !self.pauseController.waitIfPaused(shouldStop: { self.stopController.shouldStop }) {
                            recordStreamAbort("userStop", stopReason: self.stopController.shouldStop ? "用户停止" : "因安全原因已停止", status: TaskCheckpoint.statusStopped)
                            return true
                        }
                        let index = executedActionCount
                        executedActionCount += 1
                        self.setStatus("Execution", color: UITheme.accentBlue, spinning: true, hint: "\(index + 1) · \(action.summary)")
                        let outcome = executor.execute(action, index: index, total: max(executedActionCount, 1))
                        executedActions.append(action)
                        let line = "第\(step)轮 \(action.summary) -> \(outcomeText(outcome.outcome))"
                        roundActionResults.append(line)
                        history.append(line)
                        // 动作级增量保存：当前轮尚未完成，已完成步数保持 step-1，恢复时重试当前轮。
                        if step > 1 { cp.step = max(cp.step, step - 1) }
                        cp.nextStep = cp.step + 1
                        cp.history = Array(history.entries.suffix(40))
                        cp.lastActionSummary = action.summary
                        self.syncPendingSteering(into: &cp)
                        cp.linkedNoteIDs = self.workspace.taskNoteIDs(taskID: runRecordID)
                        let pausedNow = self.pauseController.isPaused
                        cp.status = pausedNow ? TaskCheckpoint.statusPaused : TaskCheckpoint.statusRunning
                        cp.wasPaused = pausedNow
                        cp.conversation = conversation.entries
                        cp.updatedAt = Date()
                        self.checkpointStore.save(cp)
                        self.workspace.appendAudit(kind: "action", message: line)
                        _ = rawLine
                        switch outcome.outcome {
                        case .done(let message):
                            finalMessage = message
                            recordStreamAbort("done", stopReason: "模型完成", status: TaskCheckpoint.statusCompleted)
                            return true
                        case .blocked(let reason):
                            recordStreamAbort("blocked", stopReason: "安全阻断", status: TaskCheckpoint.statusBlocked, message: "被安全策略阻断：\(reason)")
                            return true
                        case .failed(let reason):
                            recordStreamAbort("failed", stopReason: "动作失败", status: TaskCheckpoint.statusFailed, message: "动作失败：\(reason)")
                            return true
                        default:
                            return false
                        }
                    }

                    func handleStreamEvents(_ events: [CommandStreamEvent]) {
                        for event in events {
                            if stopRound || streamAbortReason != nil { break }
                            switch event {
                            case .action(let action, let rawLine):
                                _ = executeStreamedAction(action, rawLine: rawLine)
                            case .parseError(let message):
                                streamParseError = message
                                recordStreamAbort("parseError", stopReason: "模型输出解析失败", status: TaskCheckpoint.statusFailed, message: "模型输出解析失败：\(message)")
                                break
                            }
                        }
                    }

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
                            onContentDelta: { [weak self] delta in
                                guard let self else { return }
                                modelReplyContent += delta
                                if !didReceiveModelDelta {
                                    didReceiveModelDelta = true
                                    self.setStatus("Generating", color: UITheme.accentBlue, spinning: true, hint: "\(config.model) · 第\(step)轮 · 生成中…")
                                }
                                if stopRound || streamAbortReason != nil { return }
                                let events = streamingParser.consume(delta)
                                handleStreamEvents(events)
                            },
                            shouldCancel: {
                                token != self.runToken || self.stopController.shouldStop || streamAbortReason != nil
                            },
                            onEvent: { [weak self] event in
                                guard let self else { return }
                                switch event {
                                case .attemptStarted(let attempt, let maxAttempts):
                                    guard attempt > 1 else { return }
                                    self.workspace.appendAudit(kind: "model", message: "第\(step)轮模型流式请求：第 \(attempt)/\(maxAttempts) 次尝试")
                                    self.setStatus("Waiting", color: UITheme.accentBlue, spinning: true, hint: "\(config.model) · 第\(step)轮 · 第 \(attempt)/\(maxAttempts) 次请求")
                                case .retrying(let attempt, let maxAttempts, let reason, let delayMs):
                                    let delayText = String(format: "%.1f", Double(delayMs) / 1000.0)
                                    self.workspace.appendAudit(kind: "model", message: "第\(step)轮模型请求失败（第 \(attempt)/\(maxAttempts) 次）：\(reason)；\(delayMs)ms 后重试")
                                    self.setStatus("Waiting", color: UITheme.accentBlue, spinning: true, hint: "\(config.model) · 第\(step)轮 · \(delayText)s 后重试（第 \(attempt + 1)/\(maxAttempts) 次）：\(reason)")
                                }
                            }
                        )
                        modelReplyContent = streamReply.content
                        reasoningCharacters = streamReply.reasoningCharacters
                        self.workspace.appendAudit(
                            kind: "model",
                            message: "第\(step)轮流式结束：耗时 \(String(format: "%.2f", streamReply.elapsed))s finish=\(streamReply.finishReason ?? "-") reasoning_chars=\(streamReply.reasoningCharacters) content_chars=\(streamReply.content.count) actions=\(executedActionCount)"
                        )
                        if streamAbortReason == nil {
                            let finish = streamReply.finishReason?.lowercased()
                            let truncated = finish == "length" || finish == "content_filter"
                            let tailEvents = streamingParser.finish(truncated: truncated)
                            handleStreamEvents(tailEvents)
                        }
                    } catch {
                        if let abort = streamAbortReason, abort != "userStop" {
                            // done/blocked/failed/parseError 是我们主动中止剩余流，属于本轮正常收尾。
                            self.workspace.appendAudit(kind: "model", message: "第\(step)轮流式提前中止（\(abort)），已执行动作不重放")
                        } else if token != self.runToken || self.stopController.shouldStop || streamAbortReason == "userStop" {
                            stopRound = true
                            roundReason = "用户停止"
                            taskStatus = TaskCheckpoint.statusStopped
                            self.workspace.appendAudit(kind: "model", message: "第\(step)轮流式请求已取消；已执行动作不重放")
                        } else if let modelError = error as? ModelError, case .cancelled = modelError {
                            throw modelError
                        } else {
                            throw error
                        }
                    }
                    if let parseError = streamParseError, streamAbortReason == nil {
                        recordStreamAbort("parseError", stopReason: "模型输出解析失败", status: TaskCheckpoint.statusFailed, message: "模型输出解析失败：\(parseError)")
                    }
                    conversation.appendUserObservation(roundObservationText, kind: "round_observation")
                    if !modelReplyContent.isEmpty {
                        conversation.appendAssistantOutput(modelReplyContent)
                    }
                    if !roundActionResults.isEmpty {
                        conversation.appendCommandResult(roundActionResults.joined(separator: "\n"))
                    }
                    previousRoundActions = executedActions
                    if let axObserver, !effectiveDryRun {
                        let events = axObserver.events(since: axBaseline)
                        let kinds = Array(Set(events.map { $0.kind.rawValue })).sorted().joined(separator: ",")
                        self.workspace.appendAudit(kind: "ax", message: "第\(step)轮后 AX 变化（非阻塞）：events=\(events.count) kinds=[\(kinds)]")
                    }
                    if reasoningCharacters > 0 {
                        self.workspace.appendAudit(kind: "model", message: "第\(step)轮模型思考字段字符数（不展示原文）：\(reasoningCharacters)")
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
                    if stopRound {
                        endReason = roundReason ?? "对话已结束"
                        switch endReason {
                        case "模型完成": taskStatus = "completed"
                        case "安全阻断": taskStatus = "blocked"
                        case "动作失败", "模型输出解析失败": taskStatus = "failed"
                        default: taskStatus = "stopped"
                        }
                        break
                    }
                    if step >= maxSteps {
                        endReason = "达到最大轮数"
                        taskStatus = TaskCheckpoint.statusMaxSteps
                        break
                    }
                    if effectiveDryRun { continue }
                    let waitPlan = TaskLoopPolicy.frameWaitPlan(for: executedActions)
                    if !waitPlan.shouldWait {
                        // 纯等待/只读/笔记/批注等不改变目标界面：不阻塞等画面，下一轮直接取新鲜帧。
                        self.workspace.appendAudit(kind: "capture", message: "第\(step)轮动作无需等待界面变化，跳过帧等待直接进入下一轮")
                        pendingFrame = nil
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
                        interruptCheck: {
                            self.steeringQueue.hasPending || self.stopController.shouldStop || token != self.runToken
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
                        pendingFrame = next
                    case .unchanged(let latest):
                        let detail = latest.map { "source=\($0.source.rawValue) seq=\($0.sequence) diff=\(String(format: "%.2f", $0.changeDifference))" } ?? "none"
                        self.workspace.appendAudit(kind: "capture", message: "第\(step)轮后画面无变化（\(detail)）")
                        endReason = "画面无变化"
                        taskStatus = TaskCheckpoint.statusPaused
                    case .failed(let reason):
                        self.workspace.appendAudit(kind: "capture", message: "第\(step)轮后等待新帧失败：\(reason)")
                        endReason = "画面无变化"
                        taskStatus = TaskCheckpoint.statusPaused
                    case .interrupted:
                        continue
                    }
                    if pendingFrame == nil { break }
                }
                }
            } catch let error as CaptureError {
                finalMessage = error.localizedDescription
                endReason = "抓屏失败"
                taskStatus = TaskCheckpoint.statusFailed
            } catch {
                if self.stopController.shouldStop || token != self.runToken {
                    finalMessage = ""
                    endReason = "用户停止"
                    taskStatus = TaskCheckpoint.statusStopped
                } else if case ModelError.cancelled = error {
                    finalMessage = ""
                    endReason = "已取消"
                    taskStatus = TaskCheckpoint.statusStopped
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
            self.physicalInputMonitor.stop()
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
                self.pauseController.reset()
                self.stopController.reset()
                self.updateSendButtonState()
                self.stylePauseButton()
                self.styleStopButton()
                let recoverable = finalCheckpoint != nil
                let color: NSColor = taskStatus == "completed" ? .systemGreen : ((taskStatus == "stopped" || taskStatus == TaskCheckpoint.statusPaused || taskStatus == TaskCheckpoint.statusMaxSteps) ? .systemOrange : .systemRed)
                let label = TaskEndPresentation.statusLabel(for: taskStatus)
                var hint = "\(elapsedText) · \(finalMessage.isEmpty ? prompt : finalMessage)"
                if recoverable { hint += " · 可在历史记录中恢复" }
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
                self.replyText = TaskEndPresentation.replyText(
                    finalMessage: finalMessage,
                    taskStatus: taskStatus,
                    statusLabel: label
                )
                self.replyIsError = TaskEndPresentation.isErrorReply(for: taskStatus)
                self.setStatus(label, color: color, hint: hint)
                self.auxiliaries.refreshHistory()
                self.workspace.appendAudit(kind: "ui", message: "任务结束状态=\(taskStatus) reason=\(elapsedText)")
                if let nextFollowPrompt {
                    self.startTask(prompt: nextFollowPrompt, dryRun: effectiveDryRun, origin: nextFollowOrigin)
                } else {
                    self.setCurrentSpeechOrigin(.text)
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

    private func presentConfirmation(action: Action, title: String, reason: String, timeout: TimeInterval, completion: @escaping (ConfirmationResult) -> Void) {
        // Guardian 审批期间立即停播并抑制新播报，避免与确认气泡/Touch ID 干扰。
        speechOutput.setApprovalActive(true)
        let panel = setupConfirmationPanelIfNeeded()
        confirmCompletion = completion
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
            finishConfirmation(.cancel("确认超时"))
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
        TouchIDAuthorizer.authenticate(reason: "允许 ScreenPilot 执行此操作") { [weak self] ok, message in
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
}
