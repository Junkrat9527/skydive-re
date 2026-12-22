import Foundation
import AppKit
import SkydiveRECore

/// 辅助窗口基类：统一无边框圆角玻璃风格 + 标题栏 + 关闭按钮。
class AuxPanelController: NSObject {
    let panel: GlassPanel
    let contentStack: NSStackView
    private let root: NSStackView
    private var contentWidthConstraint: NSLayoutConstraint!
    private var contentScrollView: NSScrollView?

    init(title: String, size: NSSize, level: NSWindow.Level = .floating) {
        let glass = GlassPanel(size: size, level: level)
        self.panel = glass
        let backdrop = glass.installBackdrop(cornerRadius: 24)

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        self.root = root
        backdrop.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -24),
            root.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 18),
            root.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -18)
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        let mark = BlossomMarkView()
        mark.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 22),
            mark.heightAnchor.constraint(equalToConstant: 22)
        ])
        let titleLabel = UIHelpers.label(title, size: 15, weight: .semibold, color: .labelColor)
        let close = UIHelpers.iconButton(symbol: "xmark", tooltip: "关闭", target: nil, action: nil)
        header.addArrangedSubview(mark)
        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(UIHelpers.spacer())
        header.addArrangedSubview(close)
        root.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(contentStack)
        contentWidthConstraint = contentStack.widthAnchor.constraint(equalTo: root.widthAnchor)
        contentWidthConstraint.isActive = true
        super.init()
        close.target = self
        close.action = #selector(closeAction)
        glass.onEscape = { [weak self] in self?.closeAction() }
    }

    /// 把内容区改为可纵向滚动，并把剩余空间留给滚动区；footer 通过 `setFixedFooter` 固定在滚动区外。
    func installScrollableContent() {
        guard contentScrollView == nil else { return }
        root.removeArrangedSubview(contentStack)
        contentStack.removeFromSuperview()
        contentWidthConstraint.isActive = false

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)

        let documentView = FlippedContentView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = documentView
        documentView.addSubview(contentStack)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            documentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            documentView.topAnchor.constraint(equalTo: clip.topAnchor),
            documentView.widthAnchor.constraint(equalTo: clip.widthAnchor),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor)
        ])

        root.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        contentScrollView = scroll
    }

    /// 固定 footer（不随内容滚动），水平铺满面板内容宽度。
    func setFixedFooter(_ footer: NSView) {
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    @objc func closeAction() {
        panel.orderOut(nil)
    }

    func show() {
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// 滚动文档视图：从顶部开始排内容。
private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 权限与引导

final class PermissionGuidePanel: AuxPanelController {
    private let onCloseOnboarding: () -> Void
    private let onOpenOnboarding: (() -> Void)?
    private var statusLabels: [PermissionKind: NSTextField] = [:]
    private var feedbackLabel: NSTextField?
    private var timer: Timer?
    private var isRefreshingStatus = false

    init(onCloseOnboarding: @escaping () -> Void, onOpenOnboarding: (() -> Void)? = nil) {
        self.onCloseOnboarding = onCloseOnboarding
        self.onOpenOnboarding = onOpenOnboarding
        super.init(title: "权限引导", size: NSSize(width: 660, height: 690))
        buildUI()
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshStatus() }
        }
    }

    deinit { timer?.invalidate() }

    private func action(for kind: PermissionKind) -> Selector {
        switch kind {
        case .screenRecording: return #selector(requestScreen)
        case .accessibility: return #selector(requestAX)
        case .microphone: return #selector(requestMic)
        case .inputMonitoring: return #selector(requestInputMonitoring)
        case .fullDiskAccess: return #selector(openFullDiskAccess)
        }
    }

    private func icon(for kind: PermissionKind) -> String {
        switch kind {
        case .screenRecording: return "display"
        case .accessibility: return "cursorarrow.rays"
        case .microphone: return "mic.fill"
        case .inputMonitoring: return "keyboard"
        case .fullDiskAccess: return "externaldrive"
        }
    }

    private func buildUI() {
        let intro = UIHelpers.wrappingLabel("Skydive RE 使用 macOS 公开权限来查看屏幕、控制 Mac 和使用语音输入。不授予语音权限也可以只使用文字输入。完全磁盘访问权限为可选项，需在系统设置中手动开启。", size: 12)
        contentStack.addArrangedSubview(intro)
        intro.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let items = PermissionGuide.items(
            status: PermissionService.status(),
            inputMonitoringAuthorized: PhysicalInputPermission.isListeningAuthorized
        )
        for item in items {
            var label: NSTextField?
            let card = makePermissionCard(
                icon: icon(for: item.kind),
                title: item.title,
                detail: item.detail,
                buttonTitle: item.actionTitle,
                action: action(for: item.kind),
                statusLabel: &label
            )
            if let label { statusLabels[item.kind] = label }
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }

        let feedback = UIHelpers.wrappingLabel("", size: 11, color: .secondaryLabelColor)
        feedback.maximumNumberOfLines = 3
        feedback.isHidden = true
        feedbackLabel = feedback
        contentStack.addArrangedSubview(feedback)
        feedback.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let guide = GlassCardView()
        let guideStack = NSStackView()
        guideStack.orientation = .vertical
        guideStack.alignment = .leading
        guideStack.spacing = 6
        guideStack.translatesAutoresizingMaskIntoConstraints = false
        guide.addSubview(guideStack)
        NSLayoutConstraint.activate([
            guideStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 14),
            guideStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -14),
            guideStack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 10),
            guideStack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -10)
        ])
        guideStack.addArrangedSubview(UIHelpers.label("键盘快捷键", size: 12, weight: .semibold))
        guideStack.addArrangedSubview(UIHelpers.wrappingLabel(PermissionGuide.shortcutGuideText, size: 11))
        contentStack.addArrangedSubview(guide)
        guide.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.alignment = .centerY
        let withoutVoice = UIHelpers.pillButton(title: "不用语音继续", target: self, action: #selector(continueWithoutVoice))
        let done = UIHelpers.pillButton(title: "完成设置", symbol: "checkmark", target: self, action: #selector(finishOnboarding), accent: true)
        buttons.addArrangedSubview(withoutVoice)
        if onOpenOnboarding != nil {
            buttons.addArrangedSubview(UIHelpers.pillButton(title: "打开新手引导", symbol: "sparkles", target: self, action: #selector(openOnboardingGuide)))
        }
        buttons.addArrangedSubview(UIHelpers.spacer())
        buttons.addArrangedSubview(done)
        contentStack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func makePermissionCard(icon: String, title: String, detail: String, buttonTitle: String, action: Selector, statusLabel: inout NSTextField?) -> GlassCardView {
        let card = GlassCardView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])
        let iconView = NSImageView(image: UITheme.symbol(icon, size: 18, weight: .medium) ?? NSImage())
        iconView.contentTintColor = UITheme.accentBlue
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26)
        ])
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.spacing = 8
        titleRow.alignment = .centerY
        let status = UIHelpers.label("检查中", size: 11, weight: .semibold, color: .secondaryLabelColor)
        statusLabel = status
        titleRow.addArrangedSubview(UIHelpers.label(title, size: 13, weight: .semibold))
        titleRow.addArrangedSubview(status)
        textStack.addArrangedSubview(titleRow)
        let detailLabel = UIHelpers.wrappingLabel(detail, size: 11)
        detailLabel.maximumNumberOfLines = 3
        textStack.addArrangedSubview(detailLabel)
        let button = UIHelpers.pillButton(title: buttonTitle, target: self, action: action)
        button.setContentHuggingPriority(.required, for: .horizontal)
        row.addArrangedSubview(iconView)
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(UIHelpers.spacer())
        row.addArrangedSubview(button)
        return card
    }

    private func refreshStatus() {
        guard Thread.isMainThread, !isRefreshingStatus else { return }
        isRefreshingStatus = true
        defer { isRefreshingStatus = false }
        let items = PermissionGuide.items(
            status: PermissionService.status(),
            inputMonitoringAuthorized: PhysicalInputPermission.isListeningAuthorized
        )
        for item in items {
            guard let label = statusLabels[item.kind] else { continue }
            if label.stringValue != item.statusText {
                label.stringValue = item.statusText
            }
            let targetColor: NSColor = item.granted == true ? .systemGreen : .systemOrange
            if label.textColor != targetColor {
                label.textColor = targetColor
            }
        }
    }

    private func setFeedback(_ text: String) {
        guard let feedbackLabel else { return }
        feedbackLabel.stringValue = text
        feedbackLabel.isHidden = false
    }

    private func openSystemSettings(for kind: PermissionKind) {
        switch kind {
        case .screenRecording: PermissionService.openScreenRecordingSettings()
        case .accessibility: PermissionService.openAccessibilitySettings()
        case .microphone: PermissionService.openMicrophoneSettings()
        case .inputMonitoring: PermissionService.openInputMonitoringSettings()
        case .fullDiskAccess: PermissionService.openFullDiskAccessSettings()
        }
    }

    /// 按钮统一入口：启动/定时刷新不会走到这里；只有用户主动点击才可能触发一次无弹窗预检后的请求。
    /// 同一权限本会话最多请求一次系统弹窗，之后只给应用内说明并打开系统设置，避免反复弹 TCC。
    private func handlePermissionAction(_ kind: PermissionKind) {
        let decision = PermissionPromptSession.shared.decide(
            for: kind,
            status: PermissionService.status(),
            inputMonitoringAuthorized: PhysicalInputPermission.isListeningAuthorized
        )
        switch decision {
        case .alreadyGranted:
            break
        case .requestSystemPrompt:
            switch kind {
            case .screenRecording:
                _ = PermissionService.requestScreenRecording()
            case .accessibility:
                _ = PermissionService.requestAccessibility()
            case .microphone:
                Task { [weak self] in
                    _ = await PermissionService.requestMicrophone()
                    await MainActor.run { self?.refreshStatus() }
                }
            case .inputMonitoring:
                _ = PhysicalInputPermission.requestListeningAccess()
            case .fullDiskAccess:
                break
            }
        case .openSystemSettings, .manualSystemSettings:
            openSystemSettings(for: kind)
        }
        setFeedback(PermissionPromptFeedback.message(for: kind, decision: decision))
        refreshStatus()
    }

    @objc private func requestScreen() { handlePermissionAction(.screenRecording) }

    @objc private func requestAX() { handlePermissionAction(.accessibility) }

    @objc private func requestMic() { handlePermissionAction(.microphone) }

    @objc private func requestInputMonitoring() { handlePermissionAction(.inputMonitoring) }

    @objc private func openFullDiskAccess() {
        // Full Disk Access 没有公开请求/查询 API：只打开系统设置深链，由用户手动开启，不伪造状态。
        handlePermissionAction(.fullDiskAccess)
    }

    @objc private func continueWithoutVoice() {
        onCloseOnboarding()
        closeAction()
    }

    @objc private func finishOnboarding() {
        onCloseOnboarding()
        closeAction()
    }

    @objc private func openOnboardingGuide() {
        closeAction()
        onOpenOnboarding?()
    }
}

/// 兼容旧名称（原 PermissionsWindowController 即现在的权限引导面板）。
typealias PermissionsWindowController = PermissionGuidePanel


// MARK: - 多步首次引导（Onboarding）

final class OnboardingWindowController: AuxPanelController {
    private let settingsStore: SettingsStore
    private let modelTester: ModelConnectionTesting
    private let onCompleted: (() -> Void)?
    private var flow = OnboardingFlow()
    private var config: AppConfig
    private var permissionStatusLabels: [PermissionKind: NSTextField] = [:]
    private var permissionFeedbackLabel: NSTextField?
    private var permissionTimer: Timer?
    private var testButton: NSButton?
    private var testResultLabel: NSTextField?
    private var isTestingConnection = false
    private var nextButton: NSButton?

    init(
        settingsStore: SettingsStore,
        modelTester: ModelConnectionTesting = DefaultModelConnectionTester(),
        onCompleted: (() -> Void)? = nil
    ) {
        self.settingsStore = settingsStore
        self.modelTester = modelTester
        self.onCompleted = onCompleted
        self.config = (try? AppConfig.load(settings: settingsStore.settings)) ?? AppConfig()
        super.init(title: "欢迎使用 Skydive RE", size: NSSize(width: 680, height: 720))
        panel.level = .floating
        render()
    }

    deinit { permissionTimer?.invalidate() }

    override func closeAction() {
        // 关闭窗口等同于跳过：记录完成，避免下次启动无限重复弹出。
        persistCompletion(skipped: true)
        panel.orderOut(nil)
    }

    override func show() {
        if !flow.completed && flow.currentStep == .welcome {
            flow.reset()
            render()
        }
        super.show()
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.nextButton else { return }
            self.panel.makeFirstResponder(button)
        }
    }

    func restart() {
        flow.reset()
        config = (try? AppConfig.load(settings: settingsStore.settings)) ?? AppConfig()
        render()
    }

    private func persistCompletion(skipped: Bool) {
        flow.finish()
        OnboardingState.markCompleted(store: settingsStore)
        onCompleted?()
    }

    private func render() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        permissionStatusLabels.removeAll()
        permissionFeedbackLabel = nil
        testButton = nil
        testResultLabel = nil
        nextButton = nil

        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let step = flow.currentStep
        let progress = UIHelpers.label("步骤 \(flow.stepNumber) / \(flow.stepCount) · \(step.title)", size: 11, weight: .semibold, color: UITheme.accentCyan)
        progress.setAccessibilityLabel("引导步骤 \(flow.stepNumber) / \(flow.stepCount)：\(step.title)")
        contentStack.addArrangedSubview(progress)

        let title = UIHelpers.label(step.title, size: 22, weight: .bold)
        title.setAccessibilityLabel(step.title)
        contentStack.addArrangedSubview(title)

        let subtitle = UIHelpers.wrappingLabel(step.subtitle, size: 13, color: .secondaryLabelColor)
        subtitle.maximumNumberOfLines = 2
        contentStack.addArrangedSubview(subtitle)
        subtitle.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        switch step {
        case .permissions:
            renderPermissionsStep()
        case .model:
            renderModelStep()
        case .welcome, .voice, .entryPoints, .finish:
            renderBullets(step.bullets)
        }

        renderNavigation()
    }

    private func renderBullets(_ bullets: [String]) {
        let card = GlassCardView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        for bullet in bullets {
            let label = UIHelpers.wrappingLabel("• \(bullet)", size: 12)
            label.maximumNumberOfLines = 3
            label.setAccessibilityLabel(bullet)
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        contentStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func icon(for kind: PermissionKind) -> String {
        switch kind {
        case .screenRecording: return "display"
        case .accessibility: return "cursorarrow.rays"
        case .microphone: return "mic.fill"
        case .inputMonitoring: return "keyboard"
        case .fullDiskAccess: return "externaldrive"
        }
    }

    private func action(for kind: PermissionKind) -> Selector {
        switch kind {
        case .screenRecording: return #selector(requestScreen)
        case .accessibility: return #selector(requestAX)
        case .microphone: return #selector(requestMic)
        case .inputMonitoring: return #selector(requestInputMonitoring)
        case .fullDiskAccess: return #selector(openFullDiskAccess)
        }
    }

    private func renderPermissionsStep() {
        let content = OnboardingPermissionContent.build(
            status: PermissionService.status(),
            inputMonitoringAuthorized: PhysicalInputPermission.isListeningAuthorized
        )
        for item in content.items {
            let card = makeCompactPermissionCard(item)
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        let footnote = UIHelpers.wrappingLabel(content.footnote, size: 10, color: .secondaryLabelColor)
        footnote.maximumNumberOfLines = 3
        permissionFeedbackLabel = footnote
        contentStack.addArrangedSubview(footnote)
        footnote.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            self?.refreshPermissionStatuses()
        }
    }

    private func makeCompactPermissionCard(_ item: PermissionGuideItem) -> GlassCardView {
        let card = GlassCardView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        ])
        let iconView = NSImageView(image: UITheme.symbol(icon(for: item.kind), size: 16, weight: .medium) ?? NSImage())
        iconView.contentTintColor = UITheme.accentBlue
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22)
        ])
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.spacing = 8
        titleRow.alignment = .centerY
        let status = UIHelpers.label(item.statusText, size: 10, weight: .semibold, color: item.granted == true ? .systemGreen : .systemOrange)
        permissionStatusLabels[item.kind] = status
        titleRow.addArrangedSubview(UIHelpers.label(item.title, size: 12, weight: .semibold))
        titleRow.addArrangedSubview(status)
        textStack.addArrangedSubview(titleRow)
        let detail = UIHelpers.wrappingLabel(item.detail, size: 10, color: .secondaryLabelColor)
        detail.maximumNumberOfLines = 2
        textStack.addArrangedSubview(detail)
        let button = UIHelpers.pillButton(title: item.actionTitle, target: self, action: action(for: item.kind))
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setAccessibilityLabel("\(item.actionTitle): \(item.title)")
        row.addArrangedSubview(iconView)
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(UIHelpers.spacer())
        row.addArrangedSubview(button)
        return card
    }

    private func refreshPermissionStatuses() {
        let items = PermissionGuide.items(
            status: PermissionService.status(),
            inputMonitoringAuthorized: PhysicalInputPermission.isListeningAuthorized
        )
        for item in items {
            guard let label = permissionStatusLabels[item.kind] else { continue }
            label.stringValue = item.statusText
            label.textColor = item.granted == true ? .systemGreen : .systemOrange
        }
    }

    private func renderModelStep() {
        let info = OnboardingModelInfo.from(config)
        let card = GlassCardView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        for line in info.displayLines {
            let label = UIHelpers.wrappingLabel(line, size: 12, weight: .medium)
            label.maximumNumberOfLines = 2
            label.isSelectable = true
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let privacy = UIHelpers.wrappingLabel(OnboardingCopy.keyPrivacyLine, size: 10, color: .secondaryLabelColor)
        stack.addArrangedSubview(privacy)
        privacy.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let testButton = UIHelpers.pillButton(title: "测试连接", symbol: "network", target: self, action: #selector(testConnection))
        testButton.setAccessibilityLabel("测试后端模型连接（不会自动请求）")
        self.testButton = testButton
        stack.addArrangedSubview(testButton)
        let result = UIHelpers.wrappingLabel("默认不发起任何网络请求；点击「测试连接」才会检查。失败不影响完成引导。", size: 11, color: .secondaryLabelColor)
        result.maximumNumberOfLines = 2
        self.testResultLabel = result
        stack.addArrangedSubview(result)
        result.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        contentStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let bullets = OnboardingStep.model.bullets
        for bullet in bullets {
            let label = UIHelpers.wrappingLabel("• \(bullet)", size: 11, color: .secondaryLabelColor)
            label.maximumNumberOfLines = 2
            contentStack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
    }

    private func renderNavigation() {
        let nav = NSStackView()
        nav.orientation = .horizontal
        nav.spacing = 10
        nav.alignment = .centerY

        let back = UIHelpers.pillButton(title: "上一步", target: self, action: #selector(goBack))
        back.isEnabled = flow.canGoBack
        back.setAccessibilityLabel("上一步")
        nav.addArrangedSubview(back)

        let skip = UIHelpers.pillButton(title: "跳过", target: self, action: #selector(skipOnboarding))
        skip.setAccessibilityLabel("跳过新手引导")
        nav.addArrangedSubview(skip)

        nav.addArrangedSubview(UIHelpers.spacer())

        let next = UIHelpers.pillButton(
            title: flow.isLast ? "完成" : "下一步",
            symbol: flow.isLast ? "checkmark" : "arrow.right",
            target: self,
            action: #selector(goNext),
            accent: true
        )
        next.setAccessibilityLabel(flow.isLast ? "完成新手引导" : "下一步")
        next.keyEquivalent = "\r"
        nextButton = next
        nav.addArrangedSubview(next)

        contentStack.addArrangedSubview(nav)
        nav.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    @objc private func goBack() {
        if flow.back() { render() }
    }

    @objc private func goNext() {
        if flow.isLast {
            persistCompletion(skipped: false)
            panel.orderOut(nil)
            return
        }
        flow.next()
        render()
    }

    @objc private func skipOnboarding() {
        persistCompletion(skipped: true)
        panel.orderOut(nil)
    }

    @objc private func testConnection() {
        guard !isTestingConnection else { return }
        isTestingConnection = true
        testButton?.isEnabled = false
        testResultLabel?.stringValue = "正在检查（仅访问配置的 /models 端点，不显示 API Key）…"
        testResultLabel?.textColor = .secondaryLabelColor
        let configSnapshot = config
        let tester = modelTester
        Task { [weak self] in
            let result = await tester.testConnection(config: configSnapshot)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTestingConnection = false
                self.testButton?.isEnabled = true
                self.testResultLabel?.stringValue = result.message
                self.testResultLabel?.textColor = result.ok ? .systemGreen : .systemOrange
            }
        }
    }

    private func setPermissionFeedback(_ text: String) {
        guard let label = permissionFeedbackLabel else { return }
        label.stringValue = text
        label.textColor = .systemOrange
    }

    private func openSystemSettings(for kind: PermissionKind) {
        switch kind {
        case .screenRecording: PermissionService.openScreenRecordingSettings()
        case .accessibility: PermissionService.openAccessibilitySettings()
        case .microphone: PermissionService.openMicrophoneSettings()
        case .inputMonitoring: PermissionService.openInputMonitoringSettings()
        case .fullDiskAccess: PermissionService.openFullDiskAccessSettings()
        }
    }

    /// 与权限引导面板共用会话级防抖：只有用户点击对应按钮才可能请求一次，之后只给说明+打开设置。
    private func handlePermissionAction(_ kind: PermissionKind) {
        let decision = PermissionPromptSession.shared.decide(
            for: kind,
            status: PermissionService.status(),
            inputMonitoringAuthorized: PhysicalInputPermission.isListeningAuthorized
        )
        switch decision {
        case .alreadyGranted:
            break
        case .requestSystemPrompt:
            switch kind {
            case .screenRecording:
                _ = PermissionService.requestScreenRecording()
            case .accessibility:
                _ = PermissionService.requestAccessibility()
            case .microphone:
                Task { [weak self] in
                    _ = await PermissionService.requestMicrophone()
                    await MainActor.run { self?.refreshPermissionStatuses() }
                }
            case .inputMonitoring:
                _ = PhysicalInputPermission.requestListeningAccess()
            case .fullDiskAccess:
                break
            }
        case .openSystemSettings, .manualSystemSettings:
            openSystemSettings(for: kind)
        }
        setPermissionFeedback(PermissionPromptFeedback.message(for: kind, decision: decision))
        refreshPermissionStatuses()
    }

    @objc private func requestScreen() { handlePermissionAction(.screenRecording) }

    @objc private func requestAX() { handlePermissionAction(.accessibility) }

    @objc private func requestMic() { handlePermissionAction(.microphone) }

    @objc private func requestInputMonitoring() { handlePermissionAction(.inputMonitoring) }

    @objc private func openFullDiskAccess() { handlePermissionAction(.fullDiskAccess) }
}

// MARK: - 设置


/// 改键录制器：点击后捕获下一个按键组合，使用公开 NSEvent 实现。
final class ShortcutRecorderButton: NSButton {
    var combo: KeyCombo = KeyCombo.defaultLauncher
    var onComboChanged: ((KeyCombo) -> Void)?
    private var recording = false

    init(combo: KeyCombo) {
        self.combo = combo
        super.init(frame: .zero)
        self.bezelStyle = .rounded
        self.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        self.title = combo.displayString
        self.target = self
        self.action = #selector(beginRecording)
        self.translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    @objc private func beginRecording() {
        recording = true
        title = "请按快捷键…"
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc 取消录制
            recording = false
            title = combo.displayString
            window?.makeFirstResponder(nil)
            return
        }
        guard recording, let captured = KeyCombo(event: event) else { return }
        if !captured.isUsable {
            NSSound.beep()
            title = "请加上 ⌘ ⌥ ⌃ 或 ⇧"
            return
        }
        recording = false
        combo = captured
        title = combo.displayString
        onComboChanged?(captured)
        window?.makeFirstResponder(nil)
    }

    override func flagsChanged(with event: NSEvent) {
        // 等待主键按下；仅修饰键变化不结束录制。
    }
}

final class SettingsWindowController: AuxPanelController {
    private let settingsStore: SettingsStore
    private let onChanged: () -> Void
    private let onShowPermissions: () -> Void
    private let onReopenOnboarding: () -> Void
    private var instructionsView: NSTextView?
    private var speedPopup: NSPopUpButton?
    private var reasoningPopup: NSPopUpButton?
    private var topOffsetSlider: NSSlider?
    private var topOffsetLabel: NSTextField?
    private var clickQuietField: NSTextField?
    private var pointerQuietField: NSTextField?
    private var keyboardQuietField: NSTextField?
    private var autoSendBox: NSButton?
    private var audioInputPopup: NSPopUpButton?
    private var audioInputDevices: [AudioInputDevice] = []
    private var displayPopup: NSPopUpButton?
    private var cursorCompositeBox: NSButton?
    private var continuousCaptureBox: NSButton?
    private var perceptionFPSField: NSTextField?
    private var perceptionMaxEdgeField: NSTextField?
    private var perceptionQualityField: NSTextField?
    private var displayInfoLabel: NSTextField?
    private var voiceInputLabel: NSTextField?
    private var keepActiveBox: NSButton?
    private var notesTopBox: NSButton?
    private var saveRecordingBox: NSButton?
    private var audioModePopup: NSPopUpButton?
    private var resolutionPopup: NSPopUpButton?
    private var codecPopup: NSPopUpButton?
    private var micGainField: NSTextField?
    private var systemGainField: NSTextField?
    private var mixSingleTrackBox: NSButton?
    private var touchIDBox: NSButton?
    private var controlShiftBox: NSButton?
    private var launcherBox: NSButton?
    private var stopShortcutBox: NSButton?
    private var keepFocusBox: NSButton?
    private var typeToSkydiveBox: NSButton?
    private var physicalPauseBox: NSButton?
    private var recordAfterBox: NSButton?
    private var splitRecordBox: NSButton?
    private var targetDeliveryBox: NSButton?
    private var safetyReviewBox: NSButton?
    private var safetyStrictnessPopup: NSPopUpButton?
    private var recordingsDirField: NSTextField?
    private var notesDirField: NSTextField?
    private var notesContextBox: NSButton?
    private var notesContextBudgetField: NSTextField?
    private var notesContextRecentBox: NSButton?
    private var axContextBox: NSButton?
    private var axContextBudgetField: NSTextField?
    private var axObserverBox: NSButton?
    private var speechPolicyPopup: NSPopUpButton?
    private var speechVoicePopup: NSPopUpButton?
    private var speechRateField: NSTextField?
    private var speechVolumeField: NSTextField?
    private var speechMaxCharsField: NSTextField?
    private var rotationField: NSTextField?
    private var trailingField: NSTextField?
    private var fpsField: NSTextField?
    private var qualityField: NSTextField?
    private var textDelayField: NSTextField?
    private var launcherRecorder: ShortcutRecorderButton?
    private var stopRecorder: ShortcutRecorderButton?
    private var shortcutErrorLabel: NSTextField?
    private var savedLabel: NSTextField?
    private var saveButton: NSButton?
    private var pendingLauncher: KeyCombo = .defaultLauncher
    private var pendingStop: KeyCombo = .defaultStop
    private let modelTester: ModelConnectionTesting
    private var modelBaseField: NSTextField?
    private var modelNameField: NSTextField?
    private var modelKeyField: NSSecureTextField?
    private var modelTimeoutField: NSTextField?
    private var modelRetriesField: NSTextField?
    private var clearStoredKeyBox: NSButton?
    private var modelErrorLabel: NSTextField?
    private var modelTestResultLabel: NSTextField?
    private var modelTestButton: NSButton?
    private var modelCancelTestButton: NSButton?
    private var modelHeaderLabel: NSTextField?
    private var modelSectionLabel: NSTextField?
    private var modelHintLabel: NSTextField?
    private var asrSectionLabel: NSTextField?
    private var asrModePopup: NSPopUpButton?
    private var asrModeDetailLabel: NSTextField?
    private var asrBaseField: NSTextField?
    private var asrWSField: NSTextField?
    private var asrModelField: NSTextField?
    private var asrKeyField: NSSecureTextField?
    private var asrClearKeyBox: NSButton?
    private var asrLanguageField: NSTextField?
    private var asrTimeoutField: NSTextField?
    private var asrSampleRateField: NSTextField?
    private var asrFormatField: NSTextField?
    private var asrChannelsField: NSTextField?
    private var asrFallbackBox: NSButton?
    private var asrErrorLabel: NSTextField?
    private var connectionLabel: NSTextField?
    private var modelTestTask: Task<Void, Never>?
    private var modelTestGeneration = 0
    private var isTestingModelConnection = false

    init(
        settingsStore: SettingsStore,
        onChanged: @escaping () -> Void,
        onShowPermissions: @escaping () -> Void,
        onReopenOnboarding: @escaping () -> Void = {},
        modelTester: ModelConnectionTesting = DefaultModelConnectionTester()
    ) {
        self.settingsStore = settingsStore
        self.modelTester = modelTester
        self.onChanged = onChanged
        self.onShowPermissions = onShowPermissions
        self.onReopenOnboarding = onReopenOnboarding
        let visibleHeight = NSScreen.main?.visibleFrame.height ?? 900
        let panelHeight = max(CGFloat(SettingsUILayout.minimumPanelHeight), min(CGFloat(SettingsUILayout.panelHeight), visibleHeight - 80))
        super.init(title: "设置", size: NSSize(width: CGFloat(SettingsUILayout.panelWidth), height: panelHeight))
        installScrollableContent()
        buildUI()
        reload()
    }

    deinit { modelTestTask?.cancel() }

    private func scrollToTop() {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let scroll = contentStack.enclosingScrollView else { return }
        scroll.layoutSubtreeIfNeeded()
        // FlippedContentView 的 (0,0) 即顶部；模型配置位于内容第一项，打开即首屏可见。
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func show(focusModelConfig: Bool = false) {
        super.show()
        scrollToTop()
        if focusModelConfig {
            scrollToTop()
            panel.makeFirstResponder(modelBaseField)
        }
        guard ProcessInfo.processInfo.environment["SKYDIVE_SETTINGS_UI_SMOKE"] == "1" else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panel.contentView?.layoutSubtreeIfNeeded()
            self.panel.contentView?.layoutSubtreeIfNeeded()
            let panelFrame = self.panel.frame
            let visible = NSScreen.main?.visibleFrame ?? .zero
            let content = self.panel.contentView
            let scroll = self.contentStack.enclosingScrollView
            let scrollInContent = scroll?.convert(scroll?.bounds ?? .zero, to: content) ?? .zero
            let docHeight = scroll?.documentView?.frame.height ?? 0
            let clipHeight = scroll?.contentView.bounds.height ?? 0
            let footer = self.savedLabel?.superview
            let save = self.saveButton
            let footerInContent = footer?.convert(footer?.bounds ?? .zero, to: content) ?? .zero
            let saveInContent = save?.convert(save?.bounds ?? .zero, to: content) ?? .zero
            let contentHeight = content?.bounds.height ?? 0
            let contentWidth = content?.bounds.width ?? 0
            let saveInside = saveInContent.height > 0 && saveInContent.minY >= 0 && saveInContent.maxY <= contentHeight && saveInContent.minX >= 0 && saveInContent.maxX <= contentWidth
            let footerOutsideScroll = !scrollInContent.intersects(footerInContent)
            let modelHeader = self.modelSectionLabel
            let modelHeaderInContent = modelHeader?.convert(modelHeader?.bounds ?? .zero, to: content) ?? .zero
            let modelBaseInContent = self.modelBaseField?.convert(self.modelBaseField?.bounds ?? .zero, to: content) ?? .zero
            let modelNameInContent = self.modelNameField?.convert(self.modelNameField?.bounds ?? .zero, to: content) ?? .zero
            let modelKeyInContent = self.modelKeyField?.convert(self.modelKeyField?.bounds ?? .zero, to: content) ?? .zero
            let modelHintInContent = self.modelHintLabel?.convert(self.modelHintLabel?.bounds ?? .zero, to: content) ?? .zero
            func visibleInScroll(_ rect: NSRect) -> Bool {
                guard rect.height > 0, !rect.isNull, !rect.isEmpty else { return false }
                let clipped = rect.intersection(scrollInContent)
                return !clipped.isNull && clipped.height >= rect.height - 1
            }
            let modelHeaderVisible = visibleInScroll(modelHeaderInContent)
            let modelFieldsVisible = visibleInScroll(modelBaseInContent)
                && visibleInScroll(modelNameInContent)
                && visibleInScroll(modelKeyInContent)
                && visibleInScroll(modelHintInContent)
            let modelIsFirst = self.contentStack.arrangedSubviews.first === modelHeader
            fputs("SETTINGS_SMOKE_PANEL=\(NSStringFromRect(panelFrame)) visible=\(NSStringFromRect(visible))\n", stderr)
            fputs("SETTINGS_SMOKE_SCROLL=\(NSStringFromRect(scrollInContent)) docH=\(docHeight) clipH=\(clipHeight)\n", stderr)
            fputs("SETTINGS_SMOKE_FOOTER=\(NSStringFromRect(footerInContent)) save=\(NSStringFromRect(saveInContent)) content=\(contentWidth)x\(contentHeight)\n", stderr)
            fputs("SETTINGS_SMOKE_MODEL=header:\(NSStringFromRect(modelHeaderInContent)) base:\(NSStringFromRect(modelBaseInContent)) name:\(NSStringFromRect(modelNameInContent)) key:\(NSStringFromRect(modelKeyInContent)) hint:\(NSStringFromRect(modelHintInContent))\n", stderr)
            fputs("SETTINGS_SMOKE_MODEL_VISIBLE=\(modelHeaderVisible) FIELDS_VISIBLE=\(modelFieldsVisible) IS_FIRST=\(modelIsFirst)\n", stderr)
            fputs("SETTINGS_SMOKE_SAVE_VISIBLE=\(saveInside) FOOTER_OUTSIDE_SCROLL=\(footerOutsideScroll) SCROLLABLE=\(docHeight > clipHeight + 1)\n", stderr)
            let asrHeader = self.asrSectionLabel
            let asrHeaderInContent = asrHeader?.convert(asrHeader?.bounds ?? .zero, to: content) ?? .zero
            let asrReachable = asrHeader != nil && docHeight > 0 && (visibleInScroll(asrHeaderInContent) || asrHeaderInContent.minY <= docHeight)
            fputs("SETTINGS_SMOKE_ASR=section:\(asrHeader != nil) header:\(NSStringFromRect(asrHeaderInContent)) modeCount=\(self.asrModePopup?.numberOfItems ?? 0) reachable=\(asrReachable)\n", stderr)
        }
    }

    private func section(_ title: String) -> NSTextField {
        UIHelpers.label(title, size: 12, weight: .semibold)
    }

    private func buildUI() {
        contentStack.spacing = 6
        // 模型配置必须位于首屏第一项，避免用户需要滚动才能找到。
        buildModelConfigSection()
        // 语音识别（ASR）分区紧随模型配置，方便在首屏下方滚动到达。
        buildASRConfigSection()

        contentStack.addArrangedSubview(section("自定义指令"))
        let (scroll, textView) = makeTextView(height: 64)
        textView.font = .systemFont(ofSize: 12)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        instructionsView = textView

        let speedRow = NSStackView()
        speedRow.orientation = .horizontal
        speedRow.alignment = .centerY
        speedRow.spacing = 10
        speedRow.addArrangedSubview(section("自动引擎"))
        let popup = NSPopUpButton()
        popup.addItems(withTitles: ModelSpeed.allCases.map { $0.settingsTitle })
        popup.translatesAutoresizingMaskIntoConstraints = false
        speedPopup = popup
        speedRow.addArrangedSubview(popup)
        speedRow.addArrangedSubview(section("推理档位"))
        let reasoning = NSPopUpButton()
        reasoning.addItems(withTitles: ReasoningEffort.allCases.map { $0.chineseShortName })
        reasoning.toolTip = "推理档位：默认不向模型发送 reasoning_effort；低/中/高仅在支持的服务上生效。"
        reasoning.translatesAutoresizingMaskIntoConstraints = false
        reasoningPopup = reasoning
        speedRow.addArrangedSubview(reasoning)
        speedRow.addArrangedSubview(UIHelpers.spacer())
        let headerModel = UIHelpers.label("", size: 11, color: .secondaryLabelColor)
        headerModel.lineBreakMode = .byTruncatingTail
        headerModel.maximumNumberOfLines = 1
        headerModel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modelHeaderLabel = headerModel
        speedRow.addArrangedSubview(headerModel)
        contentStack.addArrangedSubview(speedRow)
        speedRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        keepFocusBox = makeCheckbox("保持焦点在 Skydive RE 内")
        typeToSkydiveBox = makeCheckbox("Skydive RE 控制应用时仍可向它输入文字")
        physicalPauseBox = makeCheckbox("检测到物理键盘或鼠标输入时暂停")
        let focusStack = NSStackView(views: [keepFocusBox!, typeToSkydiveBox!, physicalPauseBox!])
        focusStack.orientation = .vertical
        focusStack.alignment = .leading
        focusStack.spacing = 4
        contentStack.addArrangedSubview(focusStack)
        contentStack.addArrangedSubview(UIHelpers.label("在你点击其他位置之前，输入会留在 Skydive RE 中。物理输入暂停需要输入监控权限。", size: 10, color: .secondaryLabelColor))

        // Shortcuts 录音器 + 冲突检测
        let shortcutRow = NSStackView()
        shortcutRow.orientation = .horizontal
        shortcutRow.alignment = .centerY
        shortcutRow.spacing = 10
        launcherBox = makeCheckbox("快捷键")
        stopShortcutBox = makeCheckbox("停止快捷键")
        let lr = ShortcutRecorderButton(combo: .defaultLauncher)
        lr.onComboChanged = { [weak self] combo in self?.recordShortcut(combo, isLauncher: true) }
        launcherRecorder = lr
        let sr = ShortcutRecorderButton(combo: .defaultStop)
        sr.onComboChanged = { [weak self] combo in self?.recordShortcut(combo, isLauncher: false) }
        stopRecorder = sr
        shortcutRow.addArrangedSubview(launcherBox!)
        shortcutRow.addArrangedSubview(lr)
        shortcutRow.addArrangedSubview(UIHelpers.spacer())
        shortcutRow.addArrangedSubview(stopShortcutBox!)
        shortcutRow.addArrangedSubview(sr)
        contentStack.addArrangedSubview(shortcutRow)
        shortcutRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        let err = UIHelpers.label("", size: 11, color: .systemRed)
        shortcutErrorLabel = err
        contentStack.addArrangedSubview(err)

        // 应用内全局快捷键：按住 Ctrl + Shift 说话（独立于上方 Shortcut/Stop shortcut）。
        controlShiftBox = makeCheckbox("按住 Ctrl + Shift 说话（应用内快捷键）")
        let ctrlRow = NSStackView()
        ctrlRow.orientation = .horizontal
        ctrlRow.alignment = .centerY
        ctrlRow.spacing = 10
        ctrlRow.addArrangedSubview(controlShiftBox!)
        ctrlRow.addArrangedSubview(UIHelpers.label("应用级全局快捷键：在任何应用和后台都生效，不修改系统键盘设置。", size: 10, color: .secondaryLabelColor))
        ctrlRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(ctrlRow)
        ctrlRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        // Capture / Connections
        contentStack.addArrangedSubview(section("截屏与感知"))
        let offsetRow = NSStackView()
        offsetRow.orientation = .horizontal
        offsetRow.alignment = .centerY
        offsetRow.spacing = 10
        offsetRow.addArrangedSubview(UIHelpers.label("输入框顶部偏移", size: 11))
        let slider = NSSlider(value: 12, minValue: 0, maxValue: 160, target: self, action: #selector(sliderChanged))
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        topOffsetSlider = slider
        let offsetValue = UIHelpers.label("12 点", size: 11, color: .secondaryLabelColor)
        topOffsetLabel = offsetValue
        offsetRow.addArrangedSubview(slider)
        offsetRow.addArrangedSubview(offsetValue)
        contentStack.addArrangedSubview(offsetRow)
        offsetRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let quietRow = NSStackView()
        quietRow.orientation = .horizontal
        quietRow.alignment = .centerY
        quietRow.spacing = 8
        clickQuietField = makeNumberField(width: 52)
        pointerQuietField = makeNumberField(width: 52)
        keyboardQuietField = makeNumberField(width: 52)
        quietRow.addArrangedSubview(UIHelpers.label("点击安静期（毫秒）", size: 11))
        quietRow.addArrangedSubview(clickQuietField!)
        quietRow.addArrangedSubview(UIHelpers.label("指针（毫秒）", size: 11))
        quietRow.addArrangedSubview(pointerQuietField!)
        quietRow.addArrangedSubview(UIHelpers.label("键盘（毫秒）", size: 11))
        quietRow.addArrangedSubview(keyboardQuietField!)
        contentStack.addArrangedSubview(quietRow)
        clickQuietField?.toolTip = "实时模式：点击/拖拽/滚动/按键/输入前，等待物理输入空闲指定毫秒数（0=关闭，0–5000）。"
        pointerQuietField?.toolTip = "实时模式：移动/滚动前等待物理指针/滚轮空闲指定毫秒数（0=关闭，0–5000）。"
        keyboardQuietField?.toolTip = "实时模式：按键/输入/按住/松开前等待物理键盘空闲指定毫秒数（0=关闭，0–5000）。"
        contentStack.addArrangedSubview(UIHelpers.label("安静期会在动作前等待真实物理输入停止（需要输入监控权限，上限 5 秒）。0 表示关闭。", size: 10, color: .secondaryLabelColor))

        // 多显示器选择：跟随鼠标 / 主显示器 / 指定某一在线显示器；单屏时仍抓唯一屏。
        let displayRow = NSStackView()
        displayRow.orientation = .horizontal
        displayRow.alignment = .centerY
        displayRow.spacing = 8
        displayRow.addArrangedSubview(UIHelpers.label("截图显示器", size: 11, weight: .medium))
        let dispPopup = NSPopUpButton()
        dispPopup.translatesAutoresizingMaskIntoConstraints = false
        dispPopup.target = self
        dispPopup.action = #selector(displaySelectionChanged)
        dispPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        displayPopup = dispPopup
        displayRow.addArrangedSubview(dispPopup)
        let refreshDisplays = UIHelpers.pillButton(title: "刷新", target: self, action: #selector(refreshDisplaysClicked))
        displayRow.addArrangedSubview(refreshDisplays)
        contentStack.addArrangedSubview(displayRow)
        displayRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        let displayInfo = UIHelpers.label("", size: 10, color: .secondaryLabelColor)
        displayInfo.lineBreakMode = .byTruncatingTail
        displayInfoLabel = displayInfo
        contentStack.addArrangedSubview(displayInfo)
        cursorCompositeBox = makeCheckbox("截图中包含鼠标光标")
        contentStack.addArrangedSubview(cursorCompositeBox!)

        // 连续屏幕感知（常驻 SCStream）：任务循环优先取最新/等待新帧，不支持/超时自动回退单帧抓屏。
        continuousCaptureBox = makeCheckbox("连续屏幕感知（SCStream）")
        contentStack.addArrangedSubview(continuousCaptureBox!)
        let perceptionRow = NSStackView()
        perceptionRow.orientation = .horizontal
        perceptionRow.alignment = .centerY
        perceptionRow.spacing = 8
        perceptionFPSField = makeNumberField(width: 44)
        perceptionMaxEdgeField = makeNumberField(width: 56)
        perceptionQualityField = makeNumberField(width: 52)
        perceptionRow.addArrangedSubview(UIHelpers.label("感知帧率（FPS）", size: 11))
        perceptionRow.addArrangedSubview(perceptionFPSField!)
        perceptionRow.addArrangedSubview(UIHelpers.label("最长边", size: 11))
        perceptionRow.addArrangedSubview(perceptionMaxEdgeField!)
        perceptionRow.addArrangedSubview(UIHelpers.label("JPEG 质量", size: 11))
        perceptionRow.addArrangedSubview(perceptionQualityField!)
        contentStack.addArrangedSubview(perceptionRow)
        perceptionRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        perceptionFPSField?.toolTip = "连续 SCStream 目标帧率（1–10，默认 3）。"
        perceptionMaxEdgeField?.toolTip = "抓取帧最长边像素（320–2560，默认 1280）。"
        perceptionQualityField?.toolTip = "抓取帧 JPEG 质量（0.1–1.0，默认 0.70）。"
        contentStack.addArrangedSubview(UIHelpers.label("连续感知跟随所选显示器，鼠标移到其他显示器时会重建流。SCStream 不可用时回退为单帧截图。", size: 10, color: .secondaryLabelColor))

        contentStack.addArrangedSubview(section("连接"))
        let connLabel = UIHelpers.label("", size: 11, color: .secondaryLabelColor)
        connLabel.lineBreakMode = .byTruncatingTail
        connectionLabel = connLabel
        contentStack.addArrangedSubview(connLabel)

        // Recording Options
        contentStack.addArrangedSubview(section("录制选项"))
        saveRecordingBox = makeCheckbox("保存任务录制")
        recordAfterBox = makeCheckbox("任务结束后继续录制")
        splitRecordBox = makeCheckbox("长录制自动分文件")
        let recChecks = NSStackView(views: [saveRecordingBox!, recordAfterBox!, splitRecordBox!])
        recChecks.orientation = .horizontal
        recChecks.spacing = 16
        contentStack.addArrangedSubview(recChecks)

        let recFormatRow = NSStackView()
        recFormatRow.orientation = .horizontal
        recFormatRow.alignment = .centerY
        recFormatRow.spacing = 8
        recFormatRow.addArrangedSubview(UIHelpers.label("分辨率", size: 11, color: .secondaryLabelColor))
        let resPopup = NSPopUpButton()
        resPopup.translatesAutoresizingMaskIntoConstraints = false
        resPopup.addItems(withTitles: RecordingResolution.allCases.map { $0.displayName })
        resPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true
        resPopup.toolTip = "视频分辨率：把所选显示器缩放到 720p/1080p 最长边，或保留原生像素。"
        resolutionPopup = resPopup
        recFormatRow.addArrangedSubview(resPopup)
        recFormatRow.addArrangedSubview(UIHelpers.label("编码", size: 11, color: .secondaryLabelColor))
        let codecPopup = NSPopUpButton()
        codecPopup.translatesAutoresizingMaskIntoConstraints = false
        codecPopup.addItems(withTitles: RecordingCodec.allCases.map { $0.displayName })
        codecPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        codecPopup.toolTip = ".mov 录制使用的视频编码（H.264 兼容性更好，HEVC 文件更小）。"
        self.codecPopup = codecPopup
        recFormatRow.addArrangedSubview(codecPopup)
        recFormatRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(recFormatRow)
        recFormatRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let recAudioRow = NSStackView()
        recAudioRow.orientation = .horizontal
        recAudioRow.alignment = .centerY
        recAudioRow.spacing = 8
        recAudioRow.addArrangedSubview(UIHelpers.label("音频来源", size: 11, color: .secondaryLabelColor))
        let audioPopup = NSPopUpButton()
        audioPopup.translatesAutoresizingMaskIntoConstraints = false
        audioPopup.addItems(withTitles: RecordingAudioMode.allCases.map { $0.displayName })
        audioPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true
        audioPopup.toolTip = "系统音频录制需要屏幕录制权限；麦克风录制需要麦克风权限。Skydive RE 不会绕过 TCC。"
        audioModePopup = audioPopup
        recAudioRow.addArrangedSubview(audioPopup)
        recAudioRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(recAudioRow)
        recAudioRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let recGainRow = NSStackView()
        recGainRow.orientation = .horizontal
        recGainRow.alignment = .centerY
        recGainRow.spacing = 8
        recGainRow.addArrangedSubview(UIHelpers.label("麦克风增益", size: 11, color: .secondaryLabelColor))
        micGainField = makeNumberField(width: 48)
        recGainRow.addArrangedSubview(micGainField!)
        recGainRow.addArrangedSubview(UIHelpers.label("系统音频增益", size: 11, color: .secondaryLabelColor))
        systemGainField = makeNumberField(width: 48)
        recGainRow.addArrangedSubview(systemGainField!)
        mixSingleTrackBox = makeCheckbox("将麦克风 + 系统音频混合为一条音轨")
        mixSingleTrackBox?.toolTip = "关闭且同时选择两个来源时，麦克风和系统音频会写成两条独立的 AAC 音轨。"
        recGainRow.addArrangedSubview(mixSingleTrackBox!)
        contentStack.addArrangedSubview(recGainRow)
        recGainRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        micGainField?.toolTip = "混音中麦克风的软件增益（0.0–2.0，默认 1.0）。"
        systemGainField?.toolTip = "混音中系统音频的软件增益（0.0–2.0，默认 1.0）。"

        let dirRow = NSStackView()
        dirRow.orientation = .horizontal
        dirRow.alignment = .centerY
        dirRow.spacing = 8
        dirRow.addArrangedSubview(UIHelpers.label("录制保存到", size: 11, color: .secondaryLabelColor))
        let dirField = NSTextField()
        dirField.font = .systemFont(ofSize: 11)
        dirField.translatesAutoresizingMaskIntoConstraints = false
        recordingsDirField = dirField
        let choose = UIHelpers.pillButton(title: "选择文件夹", target: self, action: #selector(chooseDirectory))
        let openFolder = UIHelpers.pillButton(title: "打开录制文件夹", target: self, action: #selector(openRecordingsFolder))
        dirRow.addArrangedSubview(dirField)
        dirRow.addArrangedSubview(choose)
        dirRow.addArrangedSubview(openFolder)
        contentStack.addArrangedSubview(dirRow)
        dirRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let recRow = NSStackView()
        recRow.orientation = .horizontal
        recRow.alignment = .centerY
        recRow.spacing = 8
        recRow.addArrangedSubview(UIHelpers.label("每隔", size: 11, color: .secondaryLabelColor))
        rotationField = makeNumberField(width: 48)
        recRow.addArrangedSubview(rotationField!)
        recRow.addArrangedSubview(UIHelpers.label("分钟另起新文件 · 尾部", size: 11, color: .secondaryLabelColor))
        trailingField = makeNumberField(width: 48)
        recRow.addArrangedSubview(trailingField!)
        recRow.addArrangedSubview(UIHelpers.label("秒 · 帧率", size: 11, color: .secondaryLabelColor))
        fpsField = makeNumberField(width: 48)
        recRow.addArrangedSubview(fpsField!)
        recRow.addArrangedSubview(UIHelpers.label("质量", size: 11, color: .secondaryLabelColor))
        qualityField = makeNumberField(width: 48)
        recRow.addArrangedSubview(qualityField!)
        contentStack.addArrangedSubview(recRow)
        contentStack.addArrangedSubview(UIHelpers.label("系统音频需要屏幕录制权限；麦克风需要麦克风权限。增益在应用内生效（0–2）并带削波保护；绝不绕过 macOS TCC 权限。", size: 10, color: .secondaryLabelColor))

        // Advanced / Developer
        contentStack.addArrangedSubview(section("高级"))
        let advRow = NSStackView()
        advRow.orientation = .horizontal
        advRow.alignment = .centerY
        advRow.spacing = 8
        advRow.addArrangedSubview(UIHelpers.label("文本事件延迟", size: 11))
        textDelayField = makeNumberField(width: 52)
        advRow.addArrangedSubview(textDelayField!)
        advRow.addArrangedSubview(UIHelpers.label("毫秒/字符分块（0–100）", size: 11, color: .secondaryLabelColor))
        textDelayField?.toolTip = "文本按下/抬起事件及字符分块之间的延迟，单位毫秒（0–100，默认 0.25）。"
        contentStack.addArrangedSubview(advRow)
        targetDeliveryBox = makeCheckbox("兼容旧设置：目标进程直投（postToPid）")
        targetDeliveryBox?.toolTip = "保留旧设置值以兼容已有配置。键盘/文本输入前会先激活并确认外部目标应用在前台，再用全局 HID 事件投递（Chrome/Safari 会丢弃 postToPid 键盘事件）；关闭时也使用全局 HID。"
        contentStack.addArrangedSubview(targetDeliveryBox!)

        // 本地前置安全复核（Guardian）；普通动作不弹窗。
        let safetyRow = NSStackView()
        safetyRow.orientation = .horizontal
        safetyRow.alignment = .centerY
        safetyRow.spacing = 10
        safetyReviewBox = makeCheckbox("高风险动作前进行本地安全复核")
        safetyReviewBox?.toolTip = "在执行前、SafetyGate 之后运行快速本地确定性规则。明显破坏性命令会被阻断；危险快捷键 / sudo / 凭据访问会在 Guardian 面板中确认一次。普通动作直接执行，无需确认。"
        let strictPopup = NSPopUpButton()
        strictPopup.translatesAutoresizingMaskIntoConstraints = false
        strictPopup.addItems(withTitles: ["标准（高风险确认一次）", "严格（高风险直接阻断）"])
        safetyStrictnessPopup = strictPopup
        safetyRow.addArrangedSubview(safetyReviewBox!)
        safetyRow.addArrangedSubview(UIHelpers.spacer())
        safetyRow.addArrangedSubview(UIHelpers.label("复核级别", size: 11, color: .secondaryLabelColor))
        safetyRow.addArrangedSubview(strictPopup)
        contentStack.addArrangedSubview(safetyRow)
        safetyRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        contentStack.addArrangedSubview(UIHelpers.label("Guardian 复核在本地运行（不调用 OpenAI 自动复核服务）。被阻断的动作会结束本轮；审批提示超时后自动拒绝。", size: 10, color: .secondaryLabelColor))

        // Accessibility (AX) element tree & context injection
        contentStack.addArrangedSubview(section("辅助功能（AX）"))
        let axRow = NSStackView()
        axRow.orientation = .horizontal
        axRow.alignment = .centerY
        axRow.spacing = 10
        axContextBox = makeCheckbox("向模型注入 AX 界面上下文")
        axContextBox?.toolTip = "添加前台窗口辅助功能控件的紧凑快照（受预算限制），包裹在 <ax_ui_data> 中并仅作为参考数据（绝不当作指令）。所有快照、查询和上下文中都会脱敏密码/安全输入框内容，模型不会收到这些内容。"
        axContextBudgetField = makeNumberField(width: 54)
        axContextBudgetField?.toolTip = "注入 AX 上下文的最大字符数（0 禁用，默认 3000）。"
        axObserverBox = makeCheckbox("任务期间观察 AX 界面变化")
        axObserverBox?.toolTip = "使用前台应用的 AXObserver 记录防抖后的界面变化，作为任务循环的辅助信号。确定且非阻塞：超时会回退到正常的帧变化检测。"
        axRow.addArrangedSubview(axContextBox!)
        axRow.addArrangedSubview(UIHelpers.label("字符预算", size: 11, color: .secondaryLabelColor))
        axRow.addArrangedSubview(axContextBudgetField!)
        axRow.addArrangedSubview(axObserverBox!)
        contentStack.addArrangedSubview(axRow)
        axRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        contentStack.addArrangedSubview(UIHelpers.label("需要辅助功能权限；Skydive RE 不会循环弹权限框，也绝不绕过 TCC。AX 动作仍会经过 SafetyGate 和 Guardian 复核。也可用 `skydive-re ax --query ...` 调试（只读）。", size: 10, color: .secondaryLabelColor))

        // Notes file library & model context injection
        contentStack.addArrangedSubview(section("笔记"))
        let notesDirRow = NSStackView()
        notesDirRow.orientation = .horizontal
        notesDirRow.alignment = .centerY
        notesDirRow.spacing = 8
        notesDirRow.addArrangedSubview(UIHelpers.label("笔记文件夹", size: 11, color: .secondaryLabelColor))
        let notesDir = NSTextField()
        notesDir.font = .systemFont(ofSize: 11)
        notesDir.placeholderString = SkydiveRESettings.defaultNotesDirectory
        notesDir.translatesAutoresizingMaskIntoConstraints = false
        notesDirField = notesDir
        notesDirRow.addArrangedSubview(notesDir)
        notesDirRow.addArrangedSubview(UIHelpers.pillButton(title: "选择", target: self, action: #selector(chooseNotesDirectory)))
        notesDirRow.addArrangedSubview(UIHelpers.pillButton(title: "打开", target: self, action: #selector(openNotesFolder)))
        contentStack.addArrangedSubview(notesDirRow)
        notesDirRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        let notesCtxRow = NSStackView()
        notesCtxRow.orientation = .horizontal
        notesCtxRow.alignment = .centerY
        notesCtxRow.spacing = 10
        notesContextBox = makeCheckbox("向模型上下文注入笔记")
        notesContextBox?.toolTip = "注入任务关联笔记、标记为全局上下文的笔记和最近笔记。内容包裹在 <user_notes_data> 中并仅作为参考数据，绝不当作指令。"
        notesContextBudgetField = makeNumberField(width: 54)
        notesContextBudgetField?.toolTip = "注入笔记上下文的最大字符数（0 禁用，默认 4000）。"
        notesContextRecentBox = makeCheckbox("包含最近笔记")
        notesCtxRow.addArrangedSubview(notesContextBox!)
        notesCtxRow.addArrangedSubview(UIHelpers.label("字符预算", size: 11, color: .secondaryLabelColor))
        notesCtxRow.addArrangedSubview(notesContextBudgetField!)
        notesCtxRow.addArrangedSubview(notesContextRecentBox!)
        contentStack.addArrangedSubview(notesCtxRow)
        notesCtxRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        contentStack.addArrangedSubview(UIHelpers.label("文件夹修改会在下次启动时生效。笔记文件仍以纯 Markdown 保存在笔记文件夹中。", size: 10, color: .secondaryLabelColor))

        autoSendBox = makeCheckbox("自动发送语音转写")
        keepActiveBox = makeCheckbox("隐藏输入框时保持会话运行")
        notesTopBox = makeCheckbox("笔记窗口保持置顶")
        touchIDBox = makeCheckbox("在 Guardian 确认提示中使用 Touch ID")
        touchIDBox?.toolTip = "仅在 Guardian 安全复核（或兼容确认提示）请求批准时提供 Touch ID。普通实时动作不会弹出确认。"
        let checks1 = NSStackView(views: [autoSendBox!, keepActiveBox!, notesTopBox!, touchIDBox!])
        checks1.orientation = .horizontal
        checks1.spacing = 14
        contentStack.addArrangedSubview(checks1)
        let micRow = NSStackView()
        micRow.orientation = .horizontal
        micRow.alignment = .centerY
        micRow.spacing = 8
        micRow.addArrangedSubview(UIHelpers.label("麦克风", size: 11, weight: .medium))
        let micPopup = NSPopUpButton()
        micPopup.translatesAutoresizingMaskIntoConstraints = false
        micPopup.target = self
        micPopup.action = #selector(audioInputChanged)
        micPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 230).isActive = true
        audioInputPopup = micPopup
        micRow.addArrangedSubview(micPopup)
        micRow.addArrangedSubview(UIHelpers.label("仅应用内生效；自动模式优先 Mac 内置麦克风", size: 11, color: .secondaryLabelColor))
        contentStack.addArrangedSubview(micRow)
        micRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        let voiceInputInfo = UIHelpers.label("", size: 11, color: .secondaryLabelColor)
        voiceInputInfo.lineBreakMode = .byTruncatingTail
        voiceInputInfo.usesSingleLineMode = true
        voiceInputInfo.maximumNumberOfLines = 1
        voiceInputInfo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceInputLabel = voiceInputInfo
        contentStack.addArrangedSubview(voiceInputInfo)

        // 语音回复（TTS）设置：只改应用内配置，不改系统音量/默认输出，不在此处试播。
        let speechRow = NSStackView()
        speechRow.orientation = .horizontal
        speechRow.alignment = .centerY
        speechRow.spacing = 8
        speechRow.addArrangedSubview(UIHelpers.label("语音播报回复", size: 11, weight: .medium))
        let policyPopup = NSPopUpButton()
        policyPopup.translatesAutoresizingMaskIntoConstraints = false
        policyPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
        policyPopup.addItems(withTitles: SpeechOutputPolicy.allCases.map { $0.chineseDescription })
        policyPopup.toolTip = "off=关闭；voice_only=仅语音发起/语音轮次的关键回复；always=所有任务的关键回复（仍不念普通中间动作/日志）。"
        speechPolicyPopup = policyPopup
        speechRow.addArrangedSubview(policyPopup)
        speechRow.addArrangedSubview(UIHelpers.label("语音", size: 11, weight: .medium))
        let voicePopup = NSPopUpButton()
        voicePopup.translatesAutoresizingMaskIntoConstraints = false
        voicePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 230).isActive = true
        voicePopup.toolTip = "仅应用内 TTS 语音（系统可用中文 voice 优先，空=系统默认）；不修改系统默认输出设备。"
        speechVoicePopup = voicePopup
        speechRow.addArrangedSubview(voicePopup)
        contentStack.addArrangedSubview(speechRow)
        speechRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let speechTuningRow = NSStackView()
        speechTuningRow.orientation = .horizontal
        speechTuningRow.alignment = .centerY
        speechTuningRow.spacing = 8
        speechTuningRow.addArrangedSubview(UIHelpers.label("语速（0.1–1.0）", size: 11, color: .secondaryLabelColor))
        let rateField = makeNumberField(width: 46)
        rateField.toolTip = "TTS 语速，0.1–1.0，默认 0.5。"
        speechRateField = rateField
        speechTuningRow.addArrangedSubview(rateField)
        speechTuningRow.addArrangedSubview(UIHelpers.label("音量（0–1）", size: 11, color: .secondaryLabelColor))
        let volumeField = makeNumberField(width: 46)
        volumeField.toolTip = "应用内 TTS 音量，0–1，默认 1.0；不改系统音量。"
        speechVolumeField = volumeField
        speechTuningRow.addArrangedSubview(volumeField)
        speechTuningRow.addArrangedSubview(UIHelpers.label("最大字数（40–1000）", size: 11, color: .secondaryLabelColor))
        let maxField = makeNumberField(width: 52)
        maxField.toolTip = "朗读文本最大字符数，默认 400；超出截断。"
        speechMaxCharsField = maxField
        speechTuningRow.addArrangedSubview(maxField)
        speechTuningRow.addArrangedSubview(UIHelpers.label("仅应用内 TTS；此处不试播", size: 10, color: .secondaryLabelColor))
        contentStack.addArrangedSubview(speechTuningRow)
        speechTuningRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        contentStack.addArrangedSubview(UIHelpers.label("开发者设置", size: 11, weight: .semibold, color: .secondaryLabelColor))
        let devRow = NSStackView()
        devRow.orientation = .horizontal
        devRow.spacing = 8
        let reopen = UIHelpers.pillButton(title: "重新打开引导", target: self, action: #selector(resetOnboarding))
        reopen.toolTip = "只清除应用内的引导完成标记并重新打开多步引导，不会重置 macOS TCC 权限。"
        devRow.addArrangedSubview(reopen)
        devRow.addArrangedSubview(UIHelpers.pillButton(title: "权限引导", symbol: "lock.shield", target: self, action: #selector(showPermissions)))
        contentStack.addArrangedSubview(devRow)
        let onboardingNote = UIHelpers.wrappingLabel(PermissionGuide.onboardingResetNote, size: 10)
        contentStack.addArrangedSubview(onboardingNote)
        onboardingNote.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let note = UIHelpers.wrappingLabel("模型配置与 API Key 仅保存在本机设置文件（权限 0600），不会写入日志或仓库。系统音频录制需要屏幕录制权限，麦克风录制需要麦克风权限；失败会写入本地日志。Skydive RE 不会绕过 macOS TCC。", size: 10)
        contentStack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let actions = NSStackView()
        actions.orientation = .horizontal
        actions.spacing = 8
        actions.alignment = .centerY
        let saved = UIHelpers.label("", size: 11, color: .systemGreen)
        savedLabel = saved
        let save = UIHelpers.pillButton(title: "保存设置", symbol: "checkmark", target: self, action: #selector(saveSettings), accent: true)
        saveButton = save
        actions.addArrangedSubview(UIHelpers.spacer())
        actions.addArrangedSubview(saved)
        actions.addArrangedSubview(save)
        setFixedFooter(actions)
    }

    /// 首屏顶部的模型配置分区（OpenAI 兼容 /v1；Key 仅本机保存，界面不回显；仅在用户点击时测试连接）。
    private func buildModelConfigSection() {
        let modelTitle = section(SettingsUILayout.modelSectionTitle)
        modelTitle.setAccessibilityLabel("模型配置分区")
        modelSectionLabel = modelTitle
        contentStack.addArrangedSubview(modelTitle)

        let modelBaseRow = NSStackView()
        modelBaseRow.orientation = .horizontal
        modelBaseRow.alignment = .centerY
        modelBaseRow.spacing = 8
        modelBaseRow.addArrangedSubview(UIHelpers.label("接口地址 Base URL", size: 11))
        let baseField = NSTextField()
        baseField.font = .systemFont(ofSize: 11)
        baseField.placeholderString = AppConfig.defaultBase
        baseField.translatesAutoresizingMaskIntoConstraints = false
        baseField.widthAnchor.constraint(equalToConstant: 430).isActive = true
        baseField.toolTip = "OpenAI 兼容 /v1 地址；默认 \(AppConfig.defaultBase)。支持任意本地或自建服务，不支持 OpenAI/ChatGPT 官方端点。"
        baseField.setAccessibilityLabel("模型接口地址 Base URL")
        modelBaseField = baseField
        modelBaseRow.addArrangedSubview(baseField)
        modelBaseRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modelBaseRow)
        modelBaseRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modelNameRow = NSStackView()
        modelNameRow.orientation = .horizontal
        modelNameRow.alignment = .centerY
        modelNameRow.spacing = 8
        modelNameRow.addArrangedSubview(UIHelpers.label("模型名称 Model", size: 11))
        let nameField = NSTextField()
        nameField.font = .systemFont(ofSize: 11)
        nameField.placeholderString = AppConfig.defaultModel
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.widthAnchor.constraint(equalToConstant: 430).isActive = true
        nameField.toolTip = "默认 \(AppConfig.defaultModel)；不能为空。"
        nameField.setAccessibilityLabel("模型名称")
        modelNameField = nameField
        modelNameRow.addArrangedSubview(nameField)
        modelNameRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modelNameRow)
        modelNameRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modelKeyRow = NSStackView()
        modelKeyRow.orientation = .horizontal
        modelKeyRow.alignment = .centerY
        modelKeyRow.spacing = 8
        modelKeyRow.addArrangedSubview(UIHelpers.label("API Key", size: 11))
        let keyField = NSSecureTextField()
        keyField.font = .systemFont(ofSize: 11)
        keyField.placeholderString = "未配置，输入 API Key"
        keyField.translatesAutoresizingMaskIntoConstraints = false
        keyField.widthAnchor.constraint(equalToConstant: 430).isActive = true
        keyField.toolTip = "安全输入框（圆点显示），不会回显已保存的真实 Key；留空保存保持原 Key 不变。"
        keyField.setAccessibilityLabel("API Key（安全输入，不显示明文）")
        modelKeyField = keyField
        modelKeyRow.addArrangedSubview(keyField)
        modelKeyRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modelKeyRow)
        modelKeyRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let clearKeyBox = makeCheckbox("清除设置中保存的 API Key（改用环境变量/config.json）")
        clearKeyBox.toolTip = "默认不勾选；勾选后点击「保存设置」才会清除设置文件中保存的 Key，不会影响环境变量或 config.json 中的旧配置。"
        clearStoredKeyBox = clearKeyBox
        contentStack.addArrangedSubview(clearKeyBox)

        let modelTuningRow = NSStackView()
        modelTuningRow.orientation = .horizontal
        modelTuningRow.alignment = .centerY
        modelTuningRow.spacing = 8
        modelTuningRow.addArrangedSubview(UIHelpers.label("请求超时（秒，1–600）", size: 11))
        let timeoutField = makeNumberField(width: 58)
        timeoutField.toolTip = "单次模型请求超时秒数（1–600，默认 \(Int(AppConfig.defaultTimeoutSeconds))）。"
        modelTimeoutField = timeoutField
        modelTuningRow.addArrangedSubview(timeoutField)
        modelTuningRow.addArrangedSubview(UIHelpers.label("最大重试次数（0–5）", size: 11))
        let retriesField = makeNumberField(width: 46)
        retriesField.toolTip = "临时错误/HTTP 5xx 时最大重试次数（0–5，默认 \(AppConfig.defaultMaxRetries)）。"
        modelRetriesField = retriesField
        modelTuningRow.addArrangedSubview(retriesField)
        modelTuningRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modelTuningRow)
        modelTuningRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modelTestRow = NSStackView()
        modelTestRow.orientation = .horizontal
        modelTestRow.alignment = .centerY
        modelTestRow.spacing = 8
        let testButton = UIHelpers.pillButton(title: "测试连接", symbol: "network", target: self, action: #selector(testModelConnectionClicked))
        testButton.toolTip = "仅在点击时向配置的 /models 发起一次 GET 检查；不显示 API Key，不自动请求。"
        testButton.setAccessibilityLabel("测试模型连接（不会自动请求）")
        modelTestButton = testButton
        let cancelButton = UIHelpers.pillButton(title: "取消测试", target: self, action: #selector(cancelModelTestClicked))
        cancelButton.isEnabled = false
        cancelButton.setAccessibilityLabel("取消模型连接测试")
        modelCancelTestButton = cancelButton
        modelTestRow.addArrangedSubview(testButton)
        modelTestRow.addArrangedSubview(cancelButton)
        modelTestRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modelTestRow)
        modelTestRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modelTestResult = UIHelpers.wrappingLabel("仅在点击「测试连接」时发起一次 GET /models 检查，不显示 API Key。", size: 11, color: .secondaryLabelColor)
        modelTestResult.maximumNumberOfLines = 2
        modelTestResultLabel = modelTestResult
        contentStack.addArrangedSubview(modelTestResult)
        modelTestResult.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modelError = UIHelpers.label("", size: 11, color: .systemRed)
        modelError.lineBreakMode = .byWordWrapping
        modelError.maximumNumberOfLines = 2
        modelErrorLabel = modelError
        contentStack.addArrangedSubview(modelError)

        let modelHint = UIHelpers.wrappingLabel("API Key 仅保存在本机 settings.json（权限 0600），输入框不按明文回显；已配置时留空保存保持不变。优先级：设置页 > 环境变量 > config.json > 默认值。默认请求仍不发送 max_tokens，默认不发送 reasoning_effort。", size: 10, color: .secondaryLabelColor)
        modelHintLabel = modelHint
        contentStack.addArrangedSubview(modelHint)
        modelHint.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    /// 语音识别（ASR）配置分区：模式、地址、模型、Key、语言、超时与流式兜底。
    private func buildASRConfigSection() {
        let title = section(SettingsUILayout.asrSectionTitle)
        title.setAccessibilityLabel("语音识别（ASR）配置分区")
        asrSectionLabel = title
        contentStack.addArrangedSubview(title)

        let modeRow = NSStackView()
        modeRow.orientation = .horizontal
        modeRow.alignment = .centerY
        modeRow.spacing = 8
        modeRow.addArrangedSubview(UIHelpers.label("ASR 模式", size: 11))
        let modePopup = NSPopUpButton()
        modePopup.translatesAutoresizingMaskIntoConstraints = false
        modePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        modePopup.addItems(withTitles: ASRMode.allCases.map { $0.title })
        modePopup.target = self
        modePopup.action = #selector(asrModeChanged)
        modePopup.toolTip = "选择语音输入模式：关闭（仅文字）、macOS 系统语音识别、OpenAI 兼容整段转写、流式 WebSocket ASR（可回退整段 HTTP）。"
        modePopup.setAccessibilityLabel("ASR 模式")
        asrModePopup = modePopup
        modeRow.addArrangedSubview(modePopup)
        modeRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modeRow)
        modeRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modeDetail = UIHelpers.wrappingLabel("", size: 10, color: .secondaryLabelColor)
        asrModeDetailLabel = modeDetail
        contentStack.addArrangedSubview(modeDetail)
        modeDetail.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let baseRow = NSStackView()
        baseRow.orientation = .horizontal
        baseRow.alignment = .centerY
        baseRow.spacing = 8
        baseRow.addArrangedSubview(UIHelpers.label("整段转写 Base URL", size: 11))
        let baseField = NSTextField()
        baseField.font = .systemFont(ofSize: 11)
        baseField.placeholderString = ASRConfig.defaultBase
        baseField.translatesAutoresizingMaskIntoConstraints = false
        baseField.widthAnchor.constraint(equalToConstant: 360).isActive = true
        baseField.toolTip = "OpenAI 兼容整段转写地址（http/https），例如 \(ASRConfig.defaultBase)；请求 POST /v1/audio/transcriptions。"
        baseField.setAccessibilityLabel("ASR 整段转写 Base URL")
        asrBaseField = baseField
        baseRow.addArrangedSubview(baseField)
        baseRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(baseRow)
        baseRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let wsRow = NSStackView()
        wsRow.orientation = .horizontal
        wsRow.alignment = .centerY
        wsRow.spacing = 8
        wsRow.addArrangedSubview(UIHelpers.label("流式 WebSocket URL", size: 11))
        let wsField = NSTextField()
        wsField.font = .systemFont(ofSize: 11)
        wsField.placeholderString = StreamingASRConfig.defaultWSURL
        wsField.translatesAutoresizingMaskIntoConstraints = false
        wsField.widthAnchor.constraint(equalToConstant: 350).isActive = true
        wsField.toolTip = "流式 WebSocket 地址（ws/wss），例如 \(StreamingASRConfig.defaultWSURL)；会自动附加采样率/格式/声道参数。"
        wsField.setAccessibilityLabel("流式 ASR WebSocket URL")
        asrWSField = wsField
        wsRow.addArrangedSubview(wsField)
        wsRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(wsRow)
        wsRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let modelRow = NSStackView()
        modelRow.orientation = .horizontal
        modelRow.alignment = .centerY
        modelRow.spacing = 8
        modelRow.addArrangedSubview(UIHelpers.label("ASR 模型名称", size: 11))
        let modelField = NSTextField()
        modelField.font = .systemFont(ofSize: 11)
        modelField.placeholderString = ASRConfig.defaultModel
        modelField.translatesAutoresizingMaskIntoConstraints = false
        modelField.widthAnchor.constraint(equalToConstant: 360).isActive = true
        modelField.toolTip = "ASR 模型名称，例如 \(ASRConfig.defaultModel)；不能为空。"
        modelField.setAccessibilityLabel("ASR 模型名称")
        asrModelField = modelField
        modelRow.addArrangedSubview(modelField)
        modelRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(modelRow)
        modelRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let keyRow = NSStackView()
        keyRow.orientation = .horizontal
        keyRow.alignment = .centerY
        keyRow.spacing = 8
        keyRow.addArrangedSubview(UIHelpers.label("ASR API Key", size: 11))
        let keyField = NSSecureTextField()
        keyField.font = .systemFont(ofSize: 11)
        keyField.placeholderString = "未配置，输入 API Key"
        keyField.translatesAutoresizingMaskIntoConstraints = false
        keyField.widthAnchor.constraint(equalToConstant: 360).isActive = true
        keyField.toolTip = "安全输入框（圆点显示），不会回显已保存的真实 Key；留空保存保持原 Key 不变。"
        keyField.setAccessibilityLabel("ASR API Key（安全输入，不显示明文）")
        asrKeyField = keyField
        keyRow.addArrangedSubview(keyField)
        keyRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(keyRow)
        keyRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let clearBox = makeCheckbox("清除设置中保存的 ASR API Key")
        clearBox.toolTip = "默认不勾选；勾选后点击「保存设置」才会清除设置文件中保存的 ASR Key。"
        asrClearKeyBox = clearBox
        contentStack.addArrangedSubview(clearBox)

        let tuneRow = NSStackView()
        tuneRow.orientation = .horizontal
        tuneRow.alignment = .centerY
        tuneRow.spacing = 8
        tuneRow.addArrangedSubview(UIHelpers.label("语言（如 zh-CN）", size: 11))
        let languageField = NSTextField()
        languageField.font = .systemFont(ofSize: 11)
        languageField.placeholderString = "zh-CN"
        languageField.translatesAutoresizingMaskIntoConstraints = false
        languageField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        languageField.toolTip = "系统语音识别与整段转写可选语言代码，默认 zh-CN。"
        asrLanguageField = languageField
        tuneRow.addArrangedSubview(languageField)
        tuneRow.addArrangedSubview(UIHelpers.label("超时（秒，1–600）", size: 11))
        let timeoutField = makeNumberField(width: 58)
        timeoutField.toolTip = "ASR 识别超时秒数（1–600，默认 \(Int(SkydiveRESettings.defaultASRTimeoutSeconds))）。"
        asrTimeoutField = timeoutField
        tuneRow.addArrangedSubview(timeoutField)
        tuneRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(tuneRow)
        tuneRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let protocolRow = NSStackView()
        protocolRow.orientation = .horizontal
        protocolRow.alignment = .centerY
        protocolRow.spacing = 8
        protocolRow.addArrangedSubview(UIHelpers.label("流式协议：采样率", size: 11))
        let sampleRateField = makeNumberField(width: 62)
        sampleRateField.toolTip = "流式 WebSocket 采样率（8000–48000，默认 16000）。"
        asrSampleRateField = sampleRateField
        protocolRow.addArrangedSubview(sampleRateField)
        protocolRow.addArrangedSubview(UIHelpers.label("格式", size: 11))
        let formatField = NSTextField()
        formatField.font = .systemFont(ofSize: 11)
        formatField.placeholderString = StreamingASRConfig.defaultFormat
        formatField.translatesAutoresizingMaskIntoConstraints = false
        formatField.widthAnchor.constraint(equalToConstant: 104).isActive = true
        formatField.toolTip = "流式 WebSocket 音频格式（默认 pcm_s16le）。"
        asrFormatField = formatField
        protocolRow.addArrangedSubview(formatField)
        protocolRow.addArrangedSubview(UIHelpers.label("声道", size: 11))
        let channelsField = makeNumberField(width: 40)
        channelsField.toolTip = "流式 WebSocket 声道数（1 或 2，默认 1）。"
        asrChannelsField = channelsField
        protocolRow.addArrangedSubview(channelsField)
        protocolRow.addArrangedSubview(UIHelpers.label("（默认 16000 / pcm_s16le / 1）", size: 10, color: .secondaryLabelColor))
        protocolRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(protocolRow)
        protocolRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let fallbackBox = makeCheckbox("流式 WebSocket 不可达时回退到整段 HTTP 转写（需填写 Base URL）")
        fallbackBox.toolTip = "仅在流式模式下生效；关闭后流式失败将直接提示并降级为文字输入。"
        asrFallbackBox = fallbackBox
        contentStack.addArrangedSubview(fallbackBox)

        let error = UIHelpers.label("", size: 11, color: .systemRed)
        error.lineBreakMode = .byWordWrapping
        error.maximumNumberOfLines = 2
        error.setAccessibilityLabel("ASR 配置错误提示")
        asrErrorLabel = error
        contentStack.addArrangedSubview(error)

        let hint = UIHelpers.wrappingLabel("ASR 配置仅保存在本机 settings.json（0600），API Key 不回显明文。支持 macOS 14.0+：系统语音使用公开 Speech API（仅在使用语音时请求权限，优先本机识别）；OpenAI 兼容模式请求 POST /v1/audio/transcriptions；流式模式通过 WebSocket 转写。未配置或不可用时文字输入与桌面操作不受影响。", size: 10, color: .secondaryLabelColor)
        contentStack.addArrangedSubview(hint)
        hint.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        updateASRModeUI()
    }

    private func currentASRMode() -> ASRMode {
        let idx = max(0, min(ASRMode.allCases.count - 1, asrModePopup?.indexOfSelectedItem ?? 0))
        return ASRMode.allCases[idx]
    }

    @objc private func asrModeChanged() {
        updateASRModeUI()
        asrErrorLabel?.stringValue = ""
    }

    private func updateASRModeUI() {
        let mode = currentASRMode()
        asrModeDetailLabel?.stringValue = mode.detail
        asrModeDetailLabel?.toolTip = mode.detail
    }

    private func currentASRDraft() throws -> ASRConfigDraft {
        let s = settingsStore.settings
        let env = ProcessInfo.processInfo.environment
        let effective = ASRConfigLoader.load(environment: env, settings: s)
        let hasExistingKey = !s.asrAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (effective.batch.apiKey?.isEmpty == false)
        return try ASRConfigDraft.fromForm(
            mode: currentASRMode(),
            baseURL: asrBaseField?.stringValue ?? "",
            wsURL: asrWSField?.stringValue ?? "",
            model: asrModelField?.stringValue ?? "",
            apiKey: asrKeyField?.stringValue ?? "",
            language: asrLanguageField?.stringValue ?? "",
            timeoutText: asrTimeoutField?.stringValue ?? "",
            fallbackEnabled: asrFallbackBox?.state == .on,
            clearStoredKey: asrClearKeyBox?.state == .on,
            hasExistingKey: hasExistingKey,
            streamSampleRate: Int((asrSampleRateField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1,
            streamFormat: asrFormatField?.stringValue ?? "",
            streamChannels: Int((asrChannelsField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        )
    }

    private func recordShortcut(_ combo: KeyCombo, isLauncher: Bool) {
        let other = isLauncher ? pendingStop : pendingLauncher
        if combo.conflicts(with: other) {
            shortcutErrorLabel?.stringValue = "Skydive RE 已使用 \(combo.displayString)，请换一个快捷键。"
            if isLauncher { launcherRecorder?.combo = pendingLauncher; launcherRecorder?.title = pendingLauncher.displayString }
            else { stopRecorder?.combo = pendingStop; stopRecorder?.title = pendingStop.displayString }
            return
        }
        shortcutErrorLabel?.stringValue = ""
        if isLauncher { pendingLauncher = combo } else { pendingStop = combo }
    }

    private func makeNumberField(width: CGFloat) -> NSTextField {
        let field = NSTextField()
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.alignment = .right
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return field
    }

    private func makeCheckbox(_ title: String) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        box.font = .systemFont(ofSize: 11.5)
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func makeTextView(height: CGFloat) -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 10
        scroll.layer?.backgroundColor = UITheme.cardFill.cgColor
        scroll.layer?.borderColor = UITheme.cardStroke.cgColor
        scroll.layer?.borderWidth = 1
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        let textView = NSTextView()
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 12)
        textView.textContainerInset = NSSize(width: 8, height: 6)
        scroll.documentView = textView
        return (scroll, textView)
    }

    func reload() {
        let s = settingsStore.settings
        pendingLauncher = KeyCombo(keyCode: s.launcherShortcutKeyCode, modifiers: s.launcherShortcutModifiers)
        pendingStop = KeyCombo(keyCode: s.stopShortcutKeyCode, modifiers: s.stopShortcutModifiers)
        launcherRecorder?.combo = pendingLauncher
        launcherRecorder?.title = pendingLauncher.displayString
        stopRecorder?.combo = pendingStop
        stopRecorder?.title = pendingStop.displayString
        shortcutErrorLabel?.stringValue = ""
        instructionsView?.string = s.customInstructions
        let effectiveModel = (try? AppConfig.load(settings: s)) ?? AppConfig()
        let hasStoredKey = !s.modelAPIKey.isEmpty
        let hasEffectiveKey = hasStoredKey || (effectiveModel.apiKey?.isEmpty == false)
        modelBaseField?.stringValue = effectiveModel.apiBase
        modelNameField?.stringValue = effectiveModel.model
        modelKeyField?.stringValue = ""
        modelKeyField?.placeholderString = hasEffectiveKey ? "已配置，留空保持不变" : "未配置，输入 API Key"
        let timeoutValue = effectiveModel.timeoutSeconds
        modelTimeoutField?.stringValue = timeoutValue == timeoutValue.rounded() ? String(Int(timeoutValue)) : String(format: "%.1f", timeoutValue)
        modelRetriesField?.stringValue = "\(effectiveModel.maxRetries)"
        clearStoredKeyBox?.state = .off
        clearStoredKeyBox?.isEnabled = hasStoredKey
        modelErrorLabel?.stringValue = ""
        modelTestGeneration += 1
        modelTestTask?.cancel()
        modelTestTask = nil
        isTestingModelConnection = false
        modelTestButton?.isEnabled = true
        modelCancelTestButton?.isEnabled = false
        modelTestResultLabel?.stringValue = "仅在点击「测试连接」时发起一次 GET /models 检查，不显示 API Key。"
        modelTestResultLabel?.textColor = .secondaryLabelColor
        modelHeaderLabel?.stringValue = "模型：\(effectiveModel.model)"
        modelHeaderLabel?.toolTip = "当前接口：\(effectiveModel.apiBase)（Key \(hasEffectiveKey ? "已配置，隐藏" : "未配置")）"
        connectionLabel?.stringValue = "本机（本地抓屏） · \(effectiveModel.apiBase) · \(effectiveModel.model)"
        let processEnv = ProcessInfo.processInfo.environment
        let effectiveASR = ASRConfigLoader.load(environment: processEnv, settings: s)
        let asrMode = s.asrMode ?? effectiveASR.mode
        if let idx = ASRMode.allCases.firstIndex(of: asrMode) { asrModePopup?.selectItem(at: idx) }
        let envASRBase = (processEnv["SKYDIVE_ASR_BASE"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let envASRWS = (processEnv["SKYDIVE_ASR_WS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let envASRModel = (processEnv["SKYDIVE_ASR_MODEL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let savedASRBase = s.asrBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedASRWS = s.asrWSURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedASRModel = s.asrModel.trimmingCharacters(in: .whitespacesAndNewlines)
        asrBaseField?.stringValue = savedASRBase.isEmpty ? envASRBase : savedASRBase
        asrWSField?.stringValue = savedASRWS.isEmpty ? envASRWS : savedASRWS
        asrModelField?.stringValue = savedASRModel.isEmpty ? envASRModel : savedASRModel
        let storedASRKey = !s.asrAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let effectiveASRKey = storedASRKey || (effectiveASR.batch.apiKey?.isEmpty == false)
        asrKeyField?.stringValue = ""
        asrKeyField?.placeholderString = effectiveASRKey ? "已配置，留空保持不变" : "未配置，输入 API Key"
        asrClearKeyBox?.state = .off
        asrClearKeyBox?.isEnabled = storedASRKey
        let asrLanguage = s.asrLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        asrLanguageField?.stringValue = asrLanguage.isEmpty ? "zh-CN" : asrLanguage
        let asrTimeout = s.asrTimeoutSeconds.isFinite ? s.asrTimeoutSeconds : SkydiveRESettings.defaultASRTimeoutSeconds
        asrTimeoutField?.stringValue = asrTimeout == asrTimeout.rounded() ? String(Int(asrTimeout)) : String(format: "%.1f", asrTimeout)
        asrSampleRateField?.stringValue = "\(s.asrSampleRate)"
        asrFormatField?.stringValue = s.asrFormat
        asrChannelsField?.stringValue = "\(s.asrChannels)"
        let asrFallbackOn = s.asrMode != nil ? s.asrFallbackEnabled : effectiveASR.fallbackEnabled
        asrFallbackBox?.state = asrFallbackOn ? .on : .off
        asrErrorLabel?.stringValue = ""
        updateASRModeUI()
        if let idx = ModelSpeed.allCases.firstIndex(of: s.modelSpeed) { speedPopup?.selectItem(at: idx) }
        if let idx = ReasoningEffort.allCases.firstIndex(of: s.reasoningEffort) { reasoningPopup?.selectItem(at: idx) }
        topOffsetSlider?.doubleValue = s.composerTopOffset
        topOffsetLabel?.stringValue = "\(Int(s.composerTopOffset)) 点"
        clickQuietField?.stringValue = "\(s.clickQuietPeriodMs)"
        pointerQuietField?.stringValue = "\(s.pointerQuietPeriodMs)"
        keyboardQuietField?.stringValue = "\(s.keyboardQuietPeriodMs)"
        refreshDisplayPopup(mode: s.displaySelectionMode, uuid: s.displayUUID)
        cursorCompositeBox?.state = s.compositeVideoCursor ? .on : .off
        continuousCaptureBox?.state = s.continuousCaptureEnabled ? .on : .off
        perceptionFPSField?.stringValue = "\(s.continuousCaptureFPS)"
        perceptionMaxEdgeField?.stringValue = "\(s.continuousCaptureMaxEdge)"
        perceptionQualityField?.stringValue = String(format: "%.2f", s.continuousCaptureQuality)
        autoSendBox?.state = s.autoSendVoice ? .on : .off
        refreshAudioInputPopup(selected: s.audioInputDevice)
        let env = voiceEnvironment(for: s)
        let summary = AudioInputDeviceInfo.effectiveInputSummary(environment: env)
        voiceInputLabel?.stringValue = "语音输入：\(summary) · 按住 Ctrl + Shift 说话 / \(pendingLauncher.displayString)"
        voiceInputLabel?.toolTip = "当前输入设备：\(summary)。自动模式优先 Mac 内置麦克风；也可用环境变量 SKYDIVE_AUDIO_INPUT 显式指定。应用内选择不改系统输入设置。"
        if let policyIndex = SpeechOutputPolicy.allCases.firstIndex(of: s.speechOutputPolicy) {
            speechPolicyPopup?.selectItem(at: policyIndex)
        }
        refreshSpeechVoicePopup(selected: s.speechVoice)
        speechRateField?.stringValue = String(format: "%.2f", s.speechRate)
        speechVolumeField?.stringValue = String(format: "%.2f", s.speechVolume)
        speechMaxCharsField?.stringValue = "\(s.speechMaxChars)"
        keepActiveBox?.state = s.keepSessionsActiveWhenHidden ? .on : .off
        notesTopBox?.state = s.notesAlwaysOnTop ? .on : .off
        saveRecordingBox?.state = s.saveTaskRecordings ? .on : .off
        audioModePopup?.selectItem(at: RecordingAudioMode.allCases.firstIndex(of: s.recordingAudioMode) ?? 0)
        resolutionPopup?.selectItem(at: RecordingResolution.allCases.firstIndex(of: s.recordingResolution) ?? 0)
        codecPopup?.selectItem(at: RecordingCodec.allCases.firstIndex(of: s.recordingCodec) ?? 0)
        micGainField?.stringValue = String(format: "%.2f", s.recordingMicGain)
        systemGainField?.stringValue = String(format: "%.2f", s.recordingSystemGain)
        mixSingleTrackBox?.state = s.recordingMixToSingleTrack ? .on : .off
        recordAfterBox?.state = s.recordAfterTaskEnds ? .on : .off
        splitRecordBox?.state = s.splitLongRecordings ? .on : .off
        touchIDBox?.state = s.useTouchID ? .on : .off
        controlShiftBox?.state = s.controlShiftPTTEnabled ? .on : .off
        launcherBox?.state = s.launcherShortcutEnabled ? .on : .off
        stopShortcutBox?.state = s.stopShortcutEnabled ? .on : .off
        keepFocusBox?.state = s.keepFocusInSkydive ? .on : .off
        typeToSkydiveBox?.state = s.typeToSkydiveWhileRunning ? .on : .off
        physicalPauseBox?.state = s.pauseOnPhysicalInput ? .on : .off
        targetDeliveryBox?.state = s.postKeyboardToTargetProcess ? .on : .off
        safetyReviewBox?.state = s.autoSafetyReviewEnabled ? .on : .off
        safetyStrictnessPopup?.selectItem(at: s.safetyReviewStrictness == .strict ? 1 : 0)
        recordingsDirField?.stringValue = s.recordingsDirectory
        notesDirField?.stringValue = s.notesDirectory
        notesContextBox?.state = s.notesContextEnabled ? .on : .off
        notesContextBudgetField?.stringValue = "\(s.notesContextMaxChars)"
        notesContextRecentBox?.state = s.notesContextIncludeRecent ? .on : .off
        axContextBox?.state = s.accessibilityContextEnabled ? .on : .off
        axContextBudgetField?.stringValue = "\(s.accessibilityContextMaxChars)"
        axObserverBox?.state = s.accessibilityObserverEnabled ? .on : .off
        rotationField?.stringValue = "\(s.recordingRotationMinutes)"
        trailingField?.stringValue = "\(s.recordingTrailingSeconds)"
        fpsField?.stringValue = "\(s.recordFPS)"
        qualityField?.stringValue = String(format: "%.2f", s.recordQuality)
        textDelayField?.stringValue = String(format: "%.2f", s.textEventDelayMs)
        savedLabel?.stringValue = ""
    }

    private func voiceEnvironment(for s: SkydiveRESettings) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let explicit = (env["SKYDIVE_AUDIO_INPUT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let configured = s.audioInputDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        if explicit.isEmpty && !configured.isEmpty {
            env["SKYDIVE_AUDIO_INPUT"] = configured
        }
        return env
    }

    /// 只枚举系统 voice 元数据构建列表，不合成、不播放、不改系统默认输出。
    private func refreshSpeechVoicePopup(selected: String) {
        guard let popup = speechVoicePopup else { return }
        let chinese = SpeechVoiceCatalog.chineseVoices()
        let candidates = chinese.isEmpty ? SpeechVoiceCatalog.sorted(SpeechVoiceCatalog.systemVoices()) : chinese
        popup.removeAllItems()
        popup.addItem(withTitle: "系统默认（优先中文）")
        popup.lastItem?.representedObject = ""
        for voice in candidates {
            let quality = voice.quality > 1 ? " · 高品质" : ""
            popup.addItem(withTitle: "\(voice.name) · \(voice.language)\(quality)")
            popup.lastItem?.representedObject = voice.identifier
        }
        let desired = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        if desired.isEmpty {
            popup.selectItem(at: 0)
        } else if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == desired }) {
            popup.selectItem(at: index)
        } else if let index = popup.itemArray.firstIndex(where: {
            guard let id = $0.representedObject as? String,
                  let voice = candidates.first(where: { $0.identifier == id }) else { return false }
            return voice.name.caseInsensitiveCompare(desired) == .orderedSame
        }) {
            popup.selectItem(at: index)
        } else {
            popup.addItem(withTitle: "未找到：\(desired)")
            popup.lastItem?.representedObject = desired
            popup.selectItem(at: popup.numberOfItems - 1)
        }
    }

    private func refreshAudioInputPopup(selected: String) {
        guard let popup = audioInputPopup else { return }
        audioInputDevices = AudioInputDeviceInfo.allInputDevices()
        popup.removeAllItems()
        popup.addItem(withTitle: "自动（优先 Mac 内置麦克风）")
        popup.lastItem?.representedObject = ""
        for device in audioInputDevices {
            var tag = ""
            if device.isBuiltIn { tag = "（内置）" }
            else if device.isBluetooth { tag = "（蓝牙）" }
            let rate = device.sampleRate.map { " · \(Int($0))Hz" } ?? ""
            popup.addItem(withTitle: "\(device.name)\(tag)\(rate)")
            popup.lastItem?.representedObject = device.uid.isEmpty ? String(device.id) : device.uid
        }
        let desired = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        if desired.isEmpty {
            popup.selectItem(at: 0)
        } else if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == desired }) {
            popup.selectItem(at: index)
        } else {
            popup.addItem(withTitle: "未找到：\(desired)")
            popup.lastItem?.representedObject = desired
            popup.selectItem(at: popup.numberOfItems - 1)
        }
    }

    private func refreshDisplayPopup(mode: DisplaySelectionMode, uuid: String) {
        guard let popup = displayPopup else { return }
        let displays = ScreenCaptureService.onlineDisplays()
        popup.removeAllItems()
        popup.addItem(withTitle: "跟随鼠标（当前显示器）")
        popup.lastItem?.representedObject = "mode:follow_mouse"
        popup.addItem(withTitle: "主显示器")
        popup.lastItem?.representedObject = "mode:main"
        for (index, display) in displays.enumerated() {
            let b = display.bounds
            let role = display.isMain ? "（主屏）" : ""
            let shortUUID = String(display.uuid.prefix(8))
            let title = "显示器 \(index + 1)\(role) · \(Self.fmt(b.width))×\(Self.fmt(b.height)) pt @(\(Self.fmt(b.minX)),\(Self.fmt(b.minY))) · \(Self.fmt(display.scale))x · \(shortUUID)"
            popup.addItem(withTitle: title)
            popup.lastItem?.representedObject = "uuid:\(display.uuid)"
        }
        var selectedIndex: Int?
        switch mode {
        case .followMouse:
            selectedIndex = 0
        case .main:
            selectedIndex = 1
        case .specific:
            if !uuid.isEmpty {
                if let idx = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == "uuid:\(uuid)" }) {
                    selectedIndex = idx
                } else {
                    popup.addItem(withTitle: "已保存显示器（离线）：\(String(uuid.prefix(8)))")
                    popup.lastItem?.representedObject = "uuid:\(uuid)"
                    selectedIndex = popup.numberOfItems - 1
                }
            } else {
                selectedIndex = 0
            }
        }
        if let selectedIndex { popup.selectItem(at: selectedIndex) }
        if let info = displayInfoLabel {
            if displays.isEmpty {
                info.stringValue = "暂未检测到在线显示器（可能缺少屏幕录制权限或处于无头会话）。"
            } else {
                let cursor = ScreenCaptureService.pointerLocation()
                let cursorID = DisplaySelector.displayID(containing: cursor, in: displays)
                let onName: String = {
                    guard let cursorID, let d = displays.first(where: { $0.displayID == cursorID }) else { return "无" }
                    return "显示器 \(d.displayID)"
                }()
                info.stringValue = "\(displays.count) 台在线显示器 · 光标位于 (\(Self.fmt(cursor.x)), \(Self.fmt(cursor.y)))，在 \(onName)"
            }
        }
    }

    private static func fmt(_ value: CGFloat) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }

    @objc private func displaySelectionChanged() {
        // 选择变化时立即刷新详情行（实际保存仍走 Save，与其它设置一致）。
        if let info = displayInfoLabel {
            let rep = (displayPopup?.selectedItem?.representedObject as? String) ?? ""
            info.toolTip = rep
        }
    }

    @objc private func refreshDisplaysClicked() {
        let s = settingsStore.settings
        refreshDisplayPopup(mode: s.displaySelectionMode, uuid: s.displayUUID)
    }

    private func selectedDisplaySettings() -> (DisplaySelectionMode, String) {
        let rep = (displayPopup?.selectedItem?.representedObject as? String) ?? "mode:follow_mouse"
        if rep == "mode:main" { return (.main, "") }
        if rep == "mode:follow_mouse" { return (.followMouse, "") }
        if rep.hasPrefix("uuid:") { return (.specific, String(rep.dropFirst("uuid:".count))) }
        return (.followMouse, "")
    }

    @objc private func audioInputChanged() {
        let query = (audioInputPopup?.selectedItem?.representedObject as? String) ?? ""
        settingsStore.update { $0.audioInputDevice = query }
        onChanged()
    }

    @objc private func sliderChanged() { topOffsetLabel?.stringValue = "\(Int(topOffsetSlider?.doubleValue ?? 12)) 点" }

    @objc private func chooseDirectory() {
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        open.prompt = "选择文件夹"
        if open.runModal() == .OK, let url = open.url { recordingsDirField?.stringValue = url.path }
    }

    @objc private func openRecordingsFolder() {
        let path = recordingsDirField?.stringValue ?? settingsStore.settings.recordingsDirectory
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func chooseNotesDirectory() {
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.canCreateDirectories = true
        open.allowsMultipleSelection = false
        open.prompt = "选择笔记文件夹"
        if open.runModal() == .OK, let url = open.url { notesDirField?.stringValue = url.path }
    }

    @objc private func openNotesFolder() {
        let raw = notesDirField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let path = raw.isEmpty ? SkydiveRESettings.defaultNotesDirectory : (raw as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func showPermissions() { onShowPermissions() }

    @objc private func resetOnboarding() {
        _ = OnboardingState.reset(store: settingsStore)
        onChanged()
        onReopenOnboarding()
    }

    private func currentModelDraft() throws -> ModelConfigDraft {
        try ModelConfigDraft.fromForm(
            baseURL: modelBaseField?.stringValue ?? "",
            model: modelNameField?.stringValue ?? "",
            apiKey: modelKeyField?.stringValue ?? "",
            timeoutText: modelTimeoutField?.stringValue ?? "",
            maxRetriesText: modelRetriesField?.stringValue ?? "",
            clearStoredKey: clearStoredKeyBox?.state == .on
        )
    }

    @objc private func testModelConnectionClicked() {
        guard !isTestingModelConnection else { return }
        let draft: ModelConfigDraft
        do {
            draft = try currentModelDraft()
        } catch {
            modelErrorLabel?.stringValue = error.localizedDescription
            return
        }
        modelErrorLabel?.stringValue = ""
        let baseConfig = (try? AppConfig.load(settings: settingsStore.settings)) ?? AppConfig()
        let effectiveKey: String? = !draft.apiKey.isEmpty ? draft.apiKey : baseConfig.apiKey
        let config = AppConfig(
            apiBase: draft.baseURL,
            model: draft.model,
            apiKey: effectiveKey,
            timeoutSeconds: draft.timeoutSeconds,
            maxRetries: draft.maxRetries
        )
        modelTestGeneration += 1
        let generation = modelTestGeneration
        isTestingModelConnection = true
        modelTestButton?.isEnabled = false
        modelCancelTestButton?.isEnabled = true
        modelTestResultLabel?.stringValue = "正在测试连接（仅 GET /models，不显示 API Key）…"
        modelTestResultLabel?.textColor = .secondaryLabelColor
        let tester = modelTester
        modelTestTask = Task { [weak self] in
            let result = await tester.testConnection(config: config)
            let cancelled = Task.isCancelled
            await MainActor.run {
                guard let self, self.modelTestGeneration == generation else { return }
                self.isTestingModelConnection = false
                self.modelTestTask = nil
                self.modelTestButton?.isEnabled = true
                self.modelCancelTestButton?.isEnabled = false
                if cancelled && !result.message.contains("取消") {
                    self.modelTestResultLabel?.stringValue = "连接测试已取消"
                    self.modelTestResultLabel?.textColor = .secondaryLabelColor
                } else {
                    self.modelTestResultLabel?.stringValue = result.message
                    self.modelTestResultLabel?.textColor = result.ok ? .systemGreen : .systemOrange
                }
            }
        }
    }

    @objc private func cancelModelTestClicked() {
        guard isTestingModelConnection else { return }
        modelTestTask?.cancel()
        modelTestResultLabel?.stringValue = "正在取消连接测试…"
        modelTestResultLabel?.textColor = .secondaryLabelColor
    }

    @objc private func saveSettings() {
        modelErrorLabel?.stringValue = ""
        asrErrorLabel?.stringValue = ""
        let modelDraft: ModelConfigDraft
        do {
            modelDraft = try currentModelDraft()
        } catch {
            modelErrorLabel?.stringValue = error.localizedDescription
            savedLabel?.stringValue = ""
            return
        }
        let asrDraft: ASRConfigDraft
        do {
            asrDraft = try currentASRDraft()
        } catch {
            asrErrorLabel?.stringValue = error.localizedDescription
            savedLabel?.stringValue = ""
            return
        }
        guard let speedPopup, let idx = Optional(speedPopup.indexOfSelectedItem), idx >= 0, idx < ModelSpeed.allCases.count else { return }
        let speed = ModelSpeed.allCases[idx]
        let reasoningIndex = max(0, min(ReasoningEffort.allCases.count - 1, reasoningPopup?.indexOfSelectedItem ?? 0))
        let reasoning = ReasoningEffort.allCases[reasoningIndex]
        _ = settingsStore.update { s in
            s.customInstructions = self.instructionsView?.string ?? ""
            s.applyModelConfig(modelDraft)
            s.applyASRConfig(asrDraft)
            s.modelSpeed = speed
            s.reasoningEffort = reasoning
            s.composerTopOffset = self.topOffsetSlider?.doubleValue ?? s.composerTopOffset
            s.clickQuietPeriodMs = Int(self.clickQuietField?.stringValue ?? "") ?? s.clickQuietPeriodMs
            s.pointerQuietPeriodMs = Int(self.pointerQuietField?.stringValue ?? "") ?? s.pointerQuietPeriodMs
            s.keyboardQuietPeriodMs = Int(self.keyboardQuietField?.stringValue ?? "") ?? s.keyboardQuietPeriodMs
            let displaySelection = self.selectedDisplaySettings()
            s.displaySelectionMode = displaySelection.0
            s.displayUUID = displaySelection.1
            s.compositeVideoCursor = self.cursorCompositeBox?.state == .on
            s.continuousCaptureEnabled = self.continuousCaptureBox?.state == .on
            s.continuousCaptureFPS = Int(self.perceptionFPSField?.stringValue ?? "") ?? s.continuousCaptureFPS
            s.continuousCaptureMaxEdge = Int(self.perceptionMaxEdgeField?.stringValue ?? "") ?? s.continuousCaptureMaxEdge
            s.continuousCaptureQuality = Double(self.perceptionQualityField?.stringValue ?? "") ?? s.continuousCaptureQuality
            s.autoSendVoice = self.autoSendBox?.state == .on
            let speechPolicyIndex = max(0, min(SpeechOutputPolicy.allCases.count - 1, self.speechPolicyPopup?.indexOfSelectedItem ?? 0))
            s.speechOutputPolicy = SpeechOutputPolicy.allCases[speechPolicyIndex]
            s.speechVoice = (self.speechVoicePopup?.selectedItem?.representedObject as? String) ?? s.speechVoice
            s.speechRate = Double(self.speechRateField?.stringValue ?? "") ?? s.speechRate
            s.speechVolume = Double(self.speechVolumeField?.stringValue ?? "") ?? s.speechVolume
            s.speechMaxChars = Int(self.speechMaxCharsField?.stringValue ?? "") ?? s.speechMaxChars
            s.keepSessionsActiveWhenHidden = self.keepActiveBox?.state == .on
            s.notesAlwaysOnTop = self.notesTopBox?.state == .on
            s.saveTaskRecordings = self.saveRecordingBox?.state == .on
            let resIndex = max(0, min(RecordingResolution.allCases.count - 1, self.resolutionPopup?.indexOfSelectedItem ?? 0))
            s.recordingResolution = RecordingResolution.allCases[resIndex]
            let codecIndex = max(0, min(RecordingCodec.allCases.count - 1, self.codecPopup?.indexOfSelectedItem ?? 0))
            s.recordingCodec = RecordingCodec.allCases[codecIndex]
            let audioIndex = max(0, min(RecordingAudioMode.allCases.count - 1, self.audioModePopup?.indexOfSelectedItem ?? 0))
            s.recordingAudioMode = RecordingAudioMode.allCases[audioIndex]
            s.recordingMicGain = Double(self.micGainField?.stringValue ?? "") ?? s.recordingMicGain
            s.recordingSystemGain = Double(self.systemGainField?.stringValue ?? "") ?? s.recordingSystemGain
            s.recordingMixToSingleTrack = self.mixSingleTrackBox?.state == .on
            s.recordAfterTaskEnds = self.recordAfterBox?.state == .on
            s.splitLongRecordings = self.splitRecordBox?.state == .on
            s.useTouchID = self.touchIDBox?.state == .on
            s.controlShiftPTTEnabled = self.controlShiftBox?.state == .on
            s.launcherShortcutEnabled = self.launcherBox?.state == .on
            s.stopShortcutEnabled = self.stopShortcutBox?.state == .on
            s.keepFocusInSkydive = self.keepFocusBox?.state == .on
            s.typeToSkydiveWhileRunning = self.typeToSkydiveBox?.state == .on
            s.pauseOnPhysicalInput = self.physicalPauseBox?.state == .on
            s.postKeyboardToTargetProcess = self.targetDeliveryBox?.state == .on
            s.autoSafetyReviewEnabled = self.safetyReviewBox?.state == .on
            s.safetyReviewStrictness = (self.safetyStrictnessPopup?.indexOfSelectedItem == 1) ? .strict : .standard
            s.launcherShortcutKeyCode = self.pendingLauncher.keyCode
            s.launcherShortcutModifiers = self.pendingLauncher.modifiers
            s.stopShortcutKeyCode = self.pendingStop.keyCode
            s.stopShortcutModifiers = self.pendingStop.modifiers
            s.recordingsDirectory = self.recordingsDirField?.stringValue ?? s.recordingsDirectory
            s.notesDirectory = (self.notesDirField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            s.notesContextEnabled = self.notesContextBox?.state == .on
            s.notesContextMaxChars = Int(self.notesContextBudgetField?.stringValue ?? "") ?? s.notesContextMaxChars
            s.notesContextIncludeRecent = self.notesContextRecentBox?.state == .on
            s.accessibilityContextEnabled = self.axContextBox?.state == .on
            s.accessibilityContextMaxChars = Int(self.axContextBudgetField?.stringValue ?? "") ?? s.accessibilityContextMaxChars
            s.accessibilityObserverEnabled = self.axObserverBox?.state == .on
            s.recordingRotationMinutes = Int(self.rotationField?.stringValue ?? "") ?? s.recordingRotationMinutes
            s.recordingTrailingSeconds = Int(self.trailingField?.stringValue ?? "") ?? s.recordingTrailingSeconds
            s.recordFPS = Int(self.fpsField?.stringValue ?? "") ?? s.recordFPS
            s.recordQuality = Double(self.qualityField?.stringValue ?? "") ?? s.recordQuality
            s.textEventDelayMs = Double(self.textDelayField?.stringValue ?? "") ?? s.textEventDelayMs
        }
        onChanged()
        reload()
        savedLabel?.stringValue = "已保存"
    }
}

// MARK: - 历史

final class HistoryWindowController: AuxPanelController, NSTableViewDataSource, NSTableViewDelegate {
    private struct DisplayRow {
        let taskID: UUID?
        let title: String
        let statusText: String
        let statusColor: NSColor
        let checkpointText: String
        let checkpointColor: NSColor
        let time: Date
        let isSQLite: Bool
    }
    private let workspace: WorkspaceStore
    private let sqliteProvider: () -> SQLiteLocalStore?
    private let onRerun: (String) -> Void
    private let onResume: (UUID) -> Void
    private let tableView = NSTableView()
    private var rows: [DisplayRow] = []
    private var usingSQLiteHistory = false
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    init(
        workspace: WorkspaceStore,
        sqliteProvider: @escaping () -> SQLiteLocalStore? = { nil },
        onRerun: @escaping (String) -> Void,
        onResume: @escaping (UUID) -> Void
    ) {
        self.workspace = workspace
        self.sqliteProvider = sqliteProvider
        self.onRerun = onRerun
        self.onResume = onResume
        super.init(title: "历史记录", size: NSSize(width: 760, height: 480))
        buildUI()
        reload()
    }

    private func buildUI() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.backgroundColor = UITheme.cardFill.cgColor
        scroll.layer?.borderColor = UITheme.cardStroke.cgColor
        scroll.layer?.borderWidth = 1
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 330).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 712).isActive = true

        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.rowHeight = 30
        tableView.doubleAction = #selector(rerunClicked)
        tableView.target = self
        for (id, title, width) in [("task", "任务", 290.0), ("status", "状态", 92.0), ("checkpoint", "断点", 150.0), ("time", "时间", 142.0)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = CGFloat(width)
            tableView.addTableColumn(col)
        }
        scroll.documentView = tableView
        contentStack.addArrangedSubview(scroll)

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.alignment = .centerY
        buttons.addArrangedSubview(UIHelpers.pillButton(title: "恢复所选", symbol: "play.circle", target: self, action: #selector(resumeClicked), accent: true))
        buttons.addArrangedSubview(UIHelpers.pillButton(title: "重跑所选", symbol: "arrow.clockwise", target: self, action: #selector(rerunClicked)))
        buttons.addArrangedSubview(UIHelpers.pillButton(title: "删除所选", target: self, action: #selector(deleteClicked)))
        buttons.addArrangedSubview(UIHelpers.pillButton(title: "清空历史", target: self, action: #selector(clearClicked)))
        buttons.addArrangedSubview(UIHelpers.spacer())
        buttons.addArrangedSubview(UIHelpers.pillButton(title: "关闭", target: self, action: #selector(closeAction)))
        contentStack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalToConstant: 712).isActive = true
    }

    func reload() {
        // 优先展示本地 SQLite 的运行时/迁移历史条目；SQLite 为空时回退到 workspace 任务与 checkpoint 视图。
        if let store = sqliteProvider() {
            let page = store.historyPage(sessionID: nil, limit: 200, offset: 0)
            if !page.entries.isEmpty {
                usingSQLiteHistory = true
                rows = page.entries.map { entry in
                    let single = entry.text
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                    let roleLabel: String
                    switch entry.role {
                    case "user": roleLabel = "用户"
                    case "assistant": roleLabel = "助手"
                    case "system": roleLabel = "系统"
                    default: roleLabel = entry.role
                    }
                    let kindSuffix = entry.kind.isEmpty ? "" : " · \(entry.kind)"
                    return DisplayRow(
                        taskID: nil,
                        title: "[\(roleLabel)] \(single)",
                        statusText: "\(roleLabel)\(kindSuffix)",
                        statusColor: entry.role == "assistant" ? UITheme.accentBlue : .systemOrange,
                        checkpointText: entry.sessionID,
                        checkpointColor: .secondaryLabelColor,
                        time: Date(timeIntervalSince1970: entry.createdAt),
                        isSQLite: true
                    )
                }
                tableView.reloadData()
                return
            }
        }
        usingSQLiteHistory = false
        var checkpointsByTask: [UUID: TaskCheckpoint] = [:]
        for cp in workspace.checkpointStore.all() {
            if let taskID = cp.taskID, cp.isRecoverable {
                if let existing = checkpointsByTask[taskID], existing.updatedAt >= cp.updatedAt { continue }
                checkpointsByTask[taskID] = cp
            }
        }
        rows = workspace.tasks().map { record in
            let cp = checkpointsByTask[record.id]
            let checkpointText: String
            if let cp {
                checkpointText = "\(cp.statusDisplayName) · \(TaskStepBudget.stepCountText(step: cp.step, maxSteps: cp.totalSteps))"
            } else if record.status == "interrupted" || record.status == "paused" || record.status == "max_steps" {
                checkpointText = "无断点（可重跑）"
            } else {
                checkpointText = "—"
            }
            let green = record.status == "completed"
            let blue = record.status == "running"
            let statusColor: NSColor = green ? .systemGreen : (blue ? UITheme.accentBlue : .systemOrange)
            return DisplayRow(
                taskID: record.id,
                title: (record.dryRun ? "[演练] " : "[实时] ") + record.task,
                statusText: statusDisplay(for: record),
                statusColor: statusColor,
                checkpointText: checkpointText,
                checkpointColor: cp != nil ? UITheme.accentBlue : .secondaryLabelColor,
                time: record.updatedAt,
                isSQLite: false
            )
        }
        tableView.reloadData()
    }

    private func statusDisplay(for task: TaskRecord) -> String {
        switch task.status {
        case "completed": return "已完成"
        case "running": return "运行中"
        case "interrupted": return "已中断"
        case "stopped": return "已停止"
        case "paused": return "已暂停"
        case "failed", "error": return "出错"
        case "blocked": return "安全阻断"
        case "max_steps": return "达到上限"
        default: return task.status
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count, let column = tableColumn else { return nil }
        let id = column.identifier
        let cell: NSTextField
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField {
            cell = reused
        } else {
            let field = NSTextField(labelWithString: "")
            field.identifier = id
            field.lineBreakMode = .byTruncatingTail
            field.font = .systemFont(ofSize: 12)
            cell = field
        }
        let record = rows[row]
        switch id.rawValue {
        case "task":
            cell.stringValue = record.title
            cell.textColor = .labelColor
        case "status":
            cell.stringValue = record.statusText
            cell.textColor = record.statusColor
        case "checkpoint":
            cell.stringValue = record.checkpointText
            cell.textColor = record.checkpointColor
        default:
            cell.stringValue = formatter.string(from: record.time)
            cell.textColor = .secondaryLabelColor
        }
        return cell
    }

    @objc private func resumeClicked() {
        let row = tableView.selectedRow
        guard row >= 0, row < rows.count, let taskID = rows[row].taskID else {
            NSSound.beep()
            return
        }
        guard workspace.checkpointStore.load(forTaskID: taskID) != nil else {
            NSSound.beep()
            return
        }
        closeAction()
        onResume(taskID)
    }

    @objc private func rerunClicked() {
        let row = tableView.selectedRow
        guard row >= 0, row < rows.count, let taskID = rows[row].taskID, let task = workspace.task(id: taskID) else {
            NSSound.beep()
            return
        }
        closeAction()
        onRerun(task.task)
    }

    @objc private func deleteClicked() {
        let row = tableView.selectedRow
        guard row >= 0, row < rows.count, let taskID = rows[row].taskID else {
            NSSound.beep()
            return
        }
        workspace.deleteTask(id: taskID)
        reload()
    }

    @objc private func clearClicked() {
        workspace.clearTasks()
        reload()
    }
}

// MARK: - 笔记

final class NotesWindowController: AuxPanelController {
    private let workspace: WorkspaceStore
    private let onSettingsChanged: (Bool) -> Void
    private let currentTaskIDProvider: () -> UUID?
    private var allNotes: [NoteRecord] = []
    private var notes: [NoteRecord] = []
    private var currentID: UUID?
    private var popup: NSPopUpButton?
    private var searchField: NSSearchField?
    private var titleField: NSTextField?
    private var bodyView: NSTextView?
    private var statusLabel: NSTextField?
    private var pathLabel: NSTextField?
    private var contextBox: NSButton?
    private var linkButton: NSButton?

    init(
        workspace: WorkspaceStore,
        alwaysOnTop: Bool,
        onAlwaysOnTopChanged: @escaping (Bool) -> Void,
        currentTaskIDProvider: @escaping () -> UUID? = { nil }
    ) {
        self.workspace = workspace
        self.onSettingsChanged = { onAlwaysOnTopChanged($0) }
        self.currentTaskIDProvider = currentTaskIDProvider
        super.init(title: "笔记", size: NSSize(width: 660, height: 620), level: alwaysOnTop ? NSWindow.Level.floating : NSWindow.Level.normal)
        buildUI()
        reloadNotes()
    }

    private func buildUI() {
        searchField = NSSearchField()
        searchField?.placeholderString = "搜索笔记"
        searchField?.target = self
        searchField?.action = #selector(searchChanged)
        searchField?.translatesAutoresizingMaskIntoConstraints = false
        searchField?.widthAnchor.constraint(equalToConstant: 130).isActive = true

        popup = NSPopUpButton()
        popup?.target = self
        popup?.action = #selector(noteSelected)
        popup?.translatesAutoresizingMaskIntoConstraints = false
        titleField = NSTextField()
        titleField?.font = .systemFont(ofSize: 14, weight: .semibold)
        titleField?.placeholderString = "笔记标题"
        titleField?.translatesAutoresizingMaskIntoConstraints = false

        let (scroll, textView) = makeBodyView()
        bodyView = textView

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.addArrangedSubview(searchField!)
        row.addArrangedSubview(popup!)
        row.addArrangedSubview(UIHelpers.spacer())
        row.addArrangedSubview(UIHelpers.pillButton(title: "新建", target: self, action: #selector(newNote)))
        row.addArrangedSubview(UIHelpers.pillButton(title: "删除", target: self, action: #selector(deleteNote)))
        contentStack.addArrangedSubview(row)
        contentStack.addArrangedSubview(titleField!)
        contentStack.addArrangedSubview(scroll)
        titleField?.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let pathRow = NSStackView()
        pathRow.orientation = .horizontal
        pathRow.spacing = 8
        pathRow.alignment = .centerY
        let path = UIHelpers.label("", size: 10, color: .secondaryLabelColor)
        path.lineBreakMode = .byTruncatingMiddle
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel = path
        pathRow.addArrangedSubview(path)
        pathRow.addArrangedSubview(UIHelpers.spacer())
        pathRow.addArrangedSubview(UIHelpers.pillButton(title: "打开文件夹", symbol: "folder", target: self, action: #selector(openNotesFolder)))
        contentStack.addArrangedSubview(pathRow)
        pathRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let contextRow = NSStackView()
        contextRow.orientation = .horizontal
        contextRow.spacing = 10
        contextRow.alignment = .centerY
        contextBox = NSButton(checkboxWithTitle: "全局注入模型上下文", target: self, action: #selector(toggleIncludeInContext))
        contextBox?.font = .systemFont(ofSize: 11.5)
        contextBox?.toolTip = "开启后，每次任务请求模型时都会包含此笔记（作为不可信的用户笔记数据包裹）。"
        linkButton = UIHelpers.pillButton(title: "关联当前任务", symbol: "link", target: self, action: #selector(toggleTaskLink))
        contextRow.addArrangedSubview(contextBox!)
        contextRow.addArrangedSubview(linkButton!)
        contextRow.addArrangedSubview(UIHelpers.spacer())
        contextRow.addArrangedSubview(UIHelpers.pillButton(title: "保存", symbol: "checkmark", target: self, action: #selector(saveNote), accent: true))
        contentStack.addArrangedSubview(contextRow)
        contextRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let bottom = NSStackView()
        bottom.orientation = .horizontal
        bottom.spacing = 8
        bottom.alignment = .centerY
        statusLabel = UIHelpers.label("", size: 11, color: .secondaryLabelColor)
        let topBox = NSButton(checkboxWithTitle: "笔记窗口保持置顶", target: self, action: #selector(toggleTop))
        topBox.state = panel.level == .floating ? .on : .off
        bottom.addArrangedSubview(topBox)
        bottom.addArrangedSubview(statusLabel!)
        bottom.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(bottom)
        bottom.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func makeBodyView() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.backgroundColor = UITheme.cardFill.cgColor
        scroll.layer?.borderColor = UITheme.cardStroke.cgColor
        scroll.layer?.borderWidth = 1
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 310).isActive = true
        let textView = NSTextView()
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 10, height: 8)
        scroll.documentView = textView
        return (scroll, textView)
    }

    func reloadNotes() {
        allNotes = workspace.notes()
        applyFilter(keeping: currentID)
    }

    private func applyFilter(keeping preferredID: UUID?) {
        let query = (searchField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            notes = allNotes
        } else {
            notes = allNotes.filter { $0.title.lowercased().contains(query) || $0.body.lowercased().contains(query) }
        }
        popup?.removeAllItems()
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        for note in notes {
            popup?.addItem(withTitle: "\(note.title)  ·  \(fmt.string(from: note.updatedAt))")
        }
        let targetID = preferredID ?? currentID
        if let targetID, let idx = notes.firstIndex(where: { $0.id == targetID }) {
            currentID = targetID
            popup?.selectItem(at: idx)
            load(note: notes[idx])
        } else if let first = notes.first {
            currentID = first.id
            popup?.selectItem(at: 0)
            load(note: first)
        } else {
            currentID = nil
            loadEmpty()
        }
    }

    private func load(note: NoteRecord) {
        titleField?.stringValue = note.title
        bodyView?.string = note.body
        contextBox?.state = note.includeInContext ? .on : .off
        let linked: String
        if let taskID = note.taskID {
            linked = "已关联任务 \(taskID.uuidString.prefix(8))"
        } else {
            linked = "未关联任务"
        }
        linkButton?.title = note.taskID == nil ? "关联当前任务" : "取消任务关联"
        let path = workspace.noteFilePath(id: note.id) ?? workspace.notesDirectory
        pathLabel?.stringValue = path
        pathLabel?.toolTip = path
        statusLabel?.stringValue = "\(linked) · 保存于 \(note.updatedAt.formatted(date: .omitted, time: .shortened))"
        statusLabel?.toolTip = path
    }

    private func loadEmpty() {
        titleField?.stringValue = ""
        bodyView?.string = ""
        contextBox?.state = .off
        linkButton?.title = "关联当前任务"
        let path = workspace.notesDirectory
        pathLabel?.stringValue = path
        pathLabel?.toolTip = path
        statusLabel?.stringValue = "还没有笔记 · 点击「新建」创建"
    }

    @objc private func searchChanged() {
        applyFilter(keeping: currentID)
    }

    @objc private func noteSelected() {
        let idx = popup?.indexOfSelectedItem ?? -1
        guard idx >= 0, idx < notes.count else { return }
        currentID = notes[idx].id
        load(note: notes[idx])
    }

    @objc private func newNote() {
        if let note = workspace.createNote(title: "新建笔记", body: "") {
            currentID = note.id
            reloadNotes()
            statusLabel?.stringValue = "已创建 \(note.fileName ?? "笔记")"
        }
    }

    @objc private func deleteNote() {
        guard let currentID else { return }
        workspace.deleteNote(id: currentID)
        self.currentID = nil
        reloadNotes()
    }

    @objc private func saveNote() {
        guard let currentID else {
            if let created = workspace.createNote(title: titleField?.stringValue ?? "新建笔记", body: bodyView?.string ?? "") {
                self.currentID = created.id
                reloadNotes()
            }
            return
        }
        let title = titleField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let include = contextBox?.state == .on
        if let saved = workspace.updateNote(id: currentID, title: title.isEmpty ? "未命名笔记" : title, body: bodyView?.string ?? "", includeInContext: include) {
            notes = workspace.notes()
            reloadNotes()
            statusLabel?.stringValue = "已保存 \(saved.title)"
        }
    }

    @objc private func toggleIncludeInContext() {
        guard let currentID else { return }
        let include = contextBox?.state == .on
        workspace.setNoteIncludeInContext(id: currentID, include: include)
        reloadNotes()
        statusLabel?.stringValue = include ? "已加入全局模型上下文" : "已从全局模型上下文移除"
    }

    @objc private func toggleTaskLink() {
        guard let currentID, let note = workspace.notes().first(where: { $0.id == currentID }) else { return }
        if note.taskID != nil {
            _ = workspace.unlinkNote(noteID: currentID)
            reloadNotes()
            statusLabel?.stringValue = "已取消任务关联"
        } else {
            guard let taskID = currentTaskIDProvider() else {
                NSSound.beep()
                statusLabel?.stringValue = "当前没有可关联的任务"
                return
            }
            if workspace.linkNote(noteID: currentID, taskID: taskID) {
                reloadNotes()
                statusLabel?.stringValue = "已关联任务 \(taskID.uuidString.prefix(8))"
            }
        }
    }

    @objc private func openNotesFolder() {
        let dir = workspace.notesDirectory
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
    }

    @objc private func toggleTop() {
        let top = panel.level == .floating
        panel.level = top ? .normal : .floating
        if top { panel.orderBack(nil) } else { panel.orderFront(nil) }
        onSettingsChanged(!top)
    }
}

// MARK: - 反馈

final class FeedbackWindowController: AuxPanelController {
    private let workspace: WorkspaceStore
    private var textView: NSTextView?
    private var statusLabel: NSTextField?

    init(workspace: WorkspaceStore) {
        self.workspace = workspace
        super.init(title: "发送反馈", size: NSSize(width: 560, height: 380))
        buildUI()
    }

    private func buildUI() {
        let note = UIHelpers.wrappingLabel("反馈只保存在本地工作区，不会发送到 OpenAI 或任何服务器。", size: 12)
        contentStack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.backgroundColor = UITheme.cardFill.cgColor
        scroll.layer?.borderColor = UITheme.cardStroke.cgColor
        scroll.layer?.borderWidth = 1
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 210).isActive = true
        let textView = NSTextView()
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 10, height: 8)
        scroll.documentView = textView
        self.textView = textView
        contentStack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        statusLabel = UIHelpers.label("", size: 11, color: .systemGreen)
        row.addArrangedSubview(statusLabel!)
        row.addArrangedSubview(UIHelpers.spacer())
        row.addArrangedSubview(UIHelpers.pillButton(title: "保存到本地", symbol: "tray.and.arrow.down", target: self, action: #selector(saveFeedback), accent: true))
        contentStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    @objc private func saveFeedback() {
        let text = textView?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            statusLabel?.stringValue = "请先填写内容再保存。"
            statusLabel?.textColor = .systemOrange
            return
        }
        _ = workspace.addFeedback(text)
        textView?.string = ""
        statusLabel?.textColor = .systemGreen
        statusLabel?.stringValue = "已保存到本地（\(workspace.feedback().count)）"
    }
}

// MARK: - 诊断日志

final class DiagnosticsWindowController: AuxPanelController {
    private let workspace: WorkspaceStore
    private let queueProvider: () -> TaskQueueStateMachine
    private let telemetryProvider: () -> [LocalTelemetrySample]
    private let sqliteProvider: () -> SQLiteLocalStore?
    private let migrationProvider: () -> LocalMigrationReport?
    private var textView: NSTextView?

    init(
        workspace: WorkspaceStore,
        queueProvider: @escaping () -> TaskQueueStateMachine = { TaskQueueStateMachine() },
        telemetryProvider: @escaping () -> [LocalTelemetrySample] = { [] },
        sqliteProvider: @escaping () -> SQLiteLocalStore? = { nil },
        migrationProvider: @escaping () -> LocalMigrationReport? = { nil }
    ) {
        self.workspace = workspace
        self.queueProvider = queueProvider
        self.telemetryProvider = telemetryProvider
        self.sqliteProvider = sqliteProvider
        self.migrationProvider = migrationProvider
        super.init(title: "连接日志 / 队列 / 本地遥测", size: NSSize(width: 760, height: 520))
        buildUI()
        reload()
    }

    private func buildUI() {
        let note = UIHelpers.wrappingLabel("本地脱敏任务与动作日志，不含 API Key、截图或完整剪贴板内容。", size: 11)
        contentStack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.backgroundColor = UITheme.cardFill.cgColor
        scroll.layer?.borderColor = UITheme.cardStroke.cgColor
        scroll.layer?.borderWidth = 1
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 330).isActive = true
        let textView = NSTextView()
        textView.isEditable = false
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 8)
        scroll.documentView = textView
        self.textView = textView
        contentStack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.addArrangedSubview(UIHelpers.pillButton(title: "刷新", target: self, action: #selector(reloadAction)))
        row.addArrangedSubview(UIHelpers.pillButton(title: "清空日志", target: self, action: #selector(clearAction)))
        row.addArrangedSubview(UIHelpers.spacer())
        row.addArrangedSubview(UIHelpers.pillButton(title: "关闭", target: self, action: #selector(closeAction)))
        contentStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    func reload() {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm:ss"
        var sections: [String] = []
        sections.append(LocalTelemetrySample.disclaimer)

        let queue = queueProvider()
        var queueLines: [String] = ["=== 本地任务队列（安全单执行：同一时间最多 1 个 running；本地状态机，不冒充官方任务库） ===", queue.currentSummary]
        if queue.tasks.isEmpty {
            queueLines.append("暂无排队任务")
        } else {
            for (index, task) in queue.tasks.enumerated() {
                let active = queue.activeTaskID == task.id ? " *" : ""
                let checkpoint = task.checkpointID.map { String($0.prefix(8)) } ?? "-"
                queueLines.append("\(index + 1). [\(task.status.rawValue)]\(active) \(task.title) · 步 \(task.steps)/\(task.maxSteps) · 断点 \(checkpoint) · 恢复 \(task.resumeCount) 次\(task.pauseReason.map { " · \($0)" } ?? "")")
            }
        }
        sections.append(queueLines.joined(separator: "\n"))

        let samples = telemetryProvider().suffix(20).reversed()
        var telemetryLines: [String] = ["=== 本地遥测（本地模型往返耗时/帧采集耗时/动作耗时，非官方逐帧 RTT） ==="]
        if samples.isEmpty {
            telemetryLines.append("暂无本地遥测样本")
        } else {
            for sample in samples {
                telemetryLines.append("[\(fmt.string(from: sample.timestamp))] \(sample.summaryLine)")
            }
        }
        sections.append(telemetryLines.joined(separator: "\n"))

        if let store = sqliteProvider() {
            var storageLines = ["=== 本地 SQLite 存储（本地等价，公开表名 + 本地扩展表） ==="]
            storageLines.append("路径：\(store.path)")
            let counts: [(String, String)] = [
                ("tasks", "tasks"), ("notes", "note_files"), ("history", "history_entries"),
                ("audit", "local_audit"), ("attachments", "attachments"),
                ("attachment_chunks", "attachment_chunks"), ("transfers", "attachment_transfers"),
                ("tool_events", "tool_events")
            ]
            let summary = counts.map { label, table in "\(label)=\((try? store.rowCount(table: table)) ?? -1)" }.joined(separator: " ")
            storageLines.append("计数：\(summary)")
            if let report = migrationProvider() {
                storageLines.append("迁移：status=\(report.status) inserted=\(report.totalInserted) skipped=\(report.skippedExisting) backup=\(report.backupPath ?? "-") \(report.message)")
            }
            if !store.attachmentTransfers().isEmpty {
                storageLines.append("附件传输：\(store.attachmentTransfers().count) 条")
            }
            sections.append(storageLines.joined(separator: "\n"))
        }

        sections.append("=== 审计日志（本地脱敏，不含 API Key/截图/完整剪贴板） ===")
        let lines = workspace.audit().suffix(400).map { "\(fmt.string(from: $0.timestamp)) [\($0.kind)] \($0.message)" }
        sections.append(lines.isEmpty ? "暂无可见记录" : lines.joined(separator: "\n"))
        textView?.string = sections.joined(separator: "\n\n")
    }

    @objc private func reloadAction() { reload() }
    @objc private func clearAction() {
        workspace.clearAudit()
        reload()
    }
}

// MARK: - 启动面板（Launcher）

/// Launcher 面板：搜索/过滤最近任务、复用提示词到 Composer 或直接重跑、恢复断点、打开 Notes/History/Settings/PermissionGuide。
final class LauncherWindowController: AuxPanelController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let workspace: WorkspaceStore
    private let onFillPrompt: (String) -> Void
    private let onRerunPrompt: (String) -> Void
    private let onResumeTask: (UUID) -> Void
    private let onNewTask: () -> Void
    private let onOpenHistory: () -> Void
    private let onOpenNotes: () -> Void
    private let onOpenSettings: () -> Void
    private let onOpenPermissions: () -> Void

    private let searchField = NSSearchField()
    private let filterPopup = NSPopUpButton()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private var fillButton: NSButton!
    private var rerunButton: NSButton!
    private var resumeButton: NSButton!
    private var allItems: [LauncherTaskItem] = []
    private var items: [LauncherTaskItem] = []
    private var escapeMonitor: Any?
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    init(
        workspace: WorkspaceStore,
        onFillPrompt: @escaping (String) -> Void,
        onRerunPrompt: @escaping (String) -> Void,
        onResumeTask: @escaping (UUID) -> Void,
        onNewTask: @escaping () -> Void,
        onOpenHistory: @escaping () -> Void,
        onOpenNotes: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenPermissions: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.onFillPrompt = onFillPrompt
        self.onRerunPrompt = onRerunPrompt
        self.onResumeTask = onResumeTask
        self.onNewTask = onNewTask
        self.onOpenHistory = onOpenHistory
        self.onOpenNotes = onOpenNotes
        self.onOpenSettings = onOpenSettings
        self.onOpenPermissions = onOpenPermissions
        super.init(title: "启动面板", size: NSSize(width: 780, height: 580))
        buildUI()
        reload()
    }

    deinit {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
    }

    private func buildUI() {
        let quickRow = NSStackView()
        quickRow.orientation = .horizontal
        quickRow.alignment = .centerY
        quickRow.spacing = 8
        quickRow.translatesAutoresizingMaskIntoConstraints = false
        quickRow.addArrangedSubview(UIHelpers.pillButton(title: "新建任务", symbol: "plus", target: self, action: #selector(newTaskClicked), accent: true))
        quickRow.addArrangedSubview(UIHelpers.pillButton(title: "历史记录", symbol: "clock.arrow.circlepath", target: self, action: #selector(historyClicked)))
        quickRow.addArrangedSubview(UIHelpers.pillButton(title: "笔记", symbol: "note.text", target: self, action: #selector(notesClicked)))
        quickRow.addArrangedSubview(UIHelpers.pillButton(title: "设置", symbol: "gearshape", target: self, action: #selector(settingsClicked)))
        quickRow.addArrangedSubview(UIHelpers.pillButton(title: "权限引导", symbol: "lock.shield", target: self, action: #selector(permissionsClicked)))
        quickRow.addArrangedSubview(UIHelpers.spacer())
        contentStack.addArrangedSubview(quickRow)
        quickRow.widthAnchor.constraint(equalToConstant: 732).isActive = true

        let searchRow = NSStackView()
        searchRow.orientation = .horizontal
        searchRow.alignment = .centerY
        searchRow.spacing = 10
        searchRow.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "搜索任务标题、状态或摘要…"
        searchField.font = .systemFont(ofSize: 12)
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.setAccessibilityLabel("搜索历史任务")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 460).isActive = true
        filterPopup.addItems(withTitles: LauncherFilter.allCases.map { $0.displayName })
        filterPopup.font = .systemFont(ofSize: 12)
        filterPopup.target = self
        filterPopup.action = #selector(filterChanged)
        filterPopup.toolTip = "过滤：全部 / 最近 / 可恢复 / 已完成"
        filterPopup.translatesAutoresizingMaskIntoConstraints = false
        searchRow.addArrangedSubview(searchField)
        searchRow.addArrangedSubview(UIHelpers.spacer())
        searchRow.addArrangedSubview(UIHelpers.label("过滤", size: 11, color: .secondaryLabelColor))
        searchRow.addArrangedSubview(filterPopup)
        contentStack.addArrangedSubview(searchRow)
        searchRow.widthAnchor.constraint(equalToConstant: 732).isActive = true

        let tableContainer = NSView()
        tableContainer.translatesAutoresizingMaskIntoConstraints = false
        tableContainer.heightAnchor.constraint(equalToConstant: 330).isActive = true
        tableContainer.widthAnchor.constraint(equalToConstant: 732).isActive = true
        contentStack.addArrangedSubview(tableContainer)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 12
        scrollView.layer?.backgroundColor = UITheme.cardFill.cgColor
        scrollView.layer?.borderColor = UITheme.cardStroke.cgColor
        scrollView.layer?.borderWidth = 1
        tableContainer.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: tableContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: tableContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: tableContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: tableContainer.bottomAnchor)
        ])

        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.rowHeight = 32
        tableView.allowsMultipleSelection = false
        tableView.doubleAction = #selector(tableDoubleClicked)
        tableView.target = self
        for (id, title, width) in [("task", "任务", 292.0), ("status", "状态", 120.0), ("steps", "步骤", 62.0), ("time", "时间", 112.0), ("checkpoint", "断点", 126.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = CGFloat(width)
            column.minWidth = 48
            tableView.addTableColumn(column)
        }
        scrollView.documentView = tableView

        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.maximumNumberOfLines = 4
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        tableContainer.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: tableContainer.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableContainer.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: tableContainer.leadingAnchor, constant: 40),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: tableContainer.trailingAnchor, constant: -40)
        ])

        let bottomRow = NSStackView()
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        fillButton = UIHelpers.pillButton(title: "填入提示词", symbol: "arrow.down.doc", target: self, action: #selector(fillSelected), accent: true)
        rerunButton = UIHelpers.pillButton(title: "重跑", symbol: "arrow.clockwise", target: self, action: #selector(rerunSelected))
        resumeButton = UIHelpers.pillButton(title: "恢复任务", symbol: "play.circle", target: self, action: #selector(resumeSelected))
        fillButton.toolTip = "只把提示词填入输入框，不自动运行（也可双击任务行）"
        rerunButton.toolTip = "把提示词填入输入框并立即开始任务"
        resumeButton.toolTip = "从可恢复断点继续任务"
        bottomRow.addArrangedSubview(fillButton)
        bottomRow.addArrangedSubview(rerunButton)
        bottomRow.addArrangedSubview(resumeButton)
        bottomRow.addArrangedSubview(UIHelpers.spacer())
        bottomRow.addArrangedSubview(UIHelpers.pillButton(title: "关闭（Esc）", target: self, action: #selector(closeAction)))
        contentStack.addArrangedSubview(bottomRow)
        bottomRow.widthAnchor.constraint(equalToConstant: 732).isActive = true
        updateActionButtons()
    }

    override func show() {
        installEscapeMonitor()
        super.show()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panel.makeFirstResponder(self.searchField)
        }
    }

    override func closeAction() {
        removeEscapeMonitor()
        super.closeAction()
    }

    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.panel.isKeyWindow else { return event }
            self.closeAction()
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    func reload() {
        allItems = LauncherHistoryModel.map(tasks: workspace.tasks(), checkpoints: workspace.checkpointStore.all())
        reloadFiltered()
    }

    private func currentFilter() -> LauncherFilter {
        let index = max(0, min(LauncherFilter.allCases.count - 1, filterPopup.indexOfSelectedItem))
        return LauncherFilter.allCases[index]
    }

    private func reloadFiltered() {
        let filter = currentFilter()
        items = LauncherHistoryModel.filter(allItems, query: searchField.stringValue, filter: filter)
        tableView.reloadData()
        tableView.deselectAll(nil)
        let isEmpty = items.isEmpty
        scrollView.isHidden = isEmpty
        emptyLabel.isHidden = !isEmpty
        emptyLabel.stringValue = LauncherHistoryModel.emptyStateMessage(
            query: searchField.stringValue,
            filter: filter,
            totalCount: allItems.count
        )
        updateActionButtons()
    }

    private func selectedItem() -> LauncherTaskItem? {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return nil }
        return items[row]
    }

    private func updateActionButtons() {
        let item = selectedItem()
        fillButton?.isEnabled = item != nil
        rerunButton?.isEnabled = item != nil
        resumeButton?.isEnabled = item?.recoverable == true
        fillButton?.alphaValue = item == nil ? 0.45 : 1.0
        rerunButton?.alphaValue = item == nil ? 0.45 : 1.0
        resumeButton?.alphaValue = item?.recoverable == true ? 1.0 : 0.45
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < items.count, let column = tableColumn else { return nil }
        let item = items[row]
        let cellID = NSUserInterfaceItemIdentifier("launcher-cell-\(column.identifier.rawValue)")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            let newCell = NSTableCellView()
            newCell.identifier = cellID
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.usesSingleLineMode = true
            field.maximumNumberOfLines = 1
            field.cell?.truncatesLastVisibleLine = true
            field.font = .systemFont(ofSize: 12)
            field.textColor = .labelColor
            newCell.addSubview(field)
            newCell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: newCell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: newCell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: newCell.centerYAnchor)
            ])
            cell = newCell
        }
        let field = cell.textField
        switch column.identifier.rawValue {
        case "task":
            field?.stringValue = item.task
            field?.font = .systemFont(ofSize: 12, weight: .medium)
            field?.textColor = .labelColor
            field?.toolTip = item.task
        case "status":
            field?.stringValue = item.statusDisplayName
            field?.textColor = item.status == "completed" ? .systemGreen : (item.status == "running" ? UITheme.accentBlue : .secondaryLabelColor)
        case "steps":
            field?.stringValue = TaskStepBudget.stepCountText(step: item.steps, maxSteps: item.maxSteps)
            field?.textColor = .secondaryLabelColor
        case "time":
            field?.stringValue = formatter.string(from: item.updatedAt)
            field?.textColor = .secondaryLabelColor
        case "checkpoint":
            if item.recoverable {
                let step = item.checkpointStep ?? 0
                let total = item.checkpointTotalSteps ?? item.maxSteps
                field?.stringValue = "可恢复 · \(TaskStepBudget.stepCountText(step: step, maxSteps: total))"
                field?.textColor = .systemOrange
            } else {
                field?.stringValue = "—"
                field?.textColor = .tertiaryLabelColor
            }
        default:
            field?.stringValue = ""
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateActionButtons()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        reloadFiltered()
    }

    @objc private func searchChanged() { reloadFiltered() }
    @objc private func filterChanged() { reloadFiltered() }

    @objc private func newTaskClicked() { perform(.newTask) }
    @objc private func historyClicked() { perform(.openHistory) }
    @objc private func notesClicked() { perform(.openNotes) }
    @objc private func settingsClicked() { perform(.openSettings) }
    @objc private func permissionsClicked() { perform(.openPermissions) }

    @objc private func tableDoubleClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < items.count else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        fillSelected()
    }

    @objc private func fillSelected() {
        guard let item = selectedItem() else { return }
        perform(LauncherHistoryModel.fillCommand(for: item))
    }

    @objc private func rerunSelected() {
        guard let item = selectedItem() else { return }
        perform(LauncherHistoryModel.rerunCommand(for: item))
    }

    @objc private func resumeSelected() {
        guard let item = selectedItem(), let command = LauncherHistoryModel.resumeCommand(for: item) else { return }
        perform(command)
    }

    private func perform(_ command: LauncherCommand) {
        switch command {
        case .newTask:
            onNewTask()
            closeAction()
        case .fillPrompt(let prompt):
            onFillPrompt(prompt)
            closeAction()
        case .rerunPrompt(let prompt):
            onRerunPrompt(prompt)
            closeAction()
        case .resumeTask(let id):
            onResumeTask(id)
            closeAction()
        case .openNotes:
            onOpenNotes()
        case .openHistory:
            onOpenHistory()
        case .openSettings:
            onOpenSettings()
        case .openPermissions:
            onOpenPermissions()
        case .close:
            closeAction()
        }
    }
}

// MARK: - 管理器

final class AuxiliaryWindowManager {
    private let settingsStore: SettingsStore
    private let workspace: WorkspaceStore
    private let onSettingsChanged: () -> Void
    private let onRerunTask: (String) -> Void
    private let onFillTask: (String) -> Void
    private let onNewTask: () -> Void
    private let onOpenVoice: () -> Void
    private let onStopTask: () -> Void
    private let onResumeTask: (UUID) -> Void
    private let currentTaskIDProvider: () -> UUID?
    private let queueProvider: () -> TaskQueueStateMachine
    private let telemetryProvider: () -> [LocalTelemetrySample]
    private let sqliteProvider: () -> SQLiteLocalStore?
    private let migrationProvider: () -> LocalMigrationReport?

    private var onboarding: OnboardingWindowController?
    private var permissions: PermissionsWindowController?
    private var settings: SettingsWindowController?
    private var launcher: LauncherWindowController?
    private var history: HistoryWindowController?
    private var notes: NotesWindowController?
    private var feedback: FeedbackWindowController?
    private var diagnostics: DiagnosticsWindowController?

    init(
        settingsStore: SettingsStore,
        workspace: WorkspaceStore,
        onSettingsChanged: @escaping () -> Void,
        onRerunTask: @escaping (String) -> Void,
        onFillTask: @escaping (String) -> Void = { _ in },
        onNewTask: @escaping () -> Void = {},
        onOpenVoice: @escaping () -> Void,
        onStopTask: @escaping () -> Void,
        onResumeTask: @escaping (UUID) -> Void = { _ in },
        currentTaskIDProvider: @escaping () -> UUID? = { nil },
        queueProvider: @escaping () -> TaskQueueStateMachine = { TaskQueueStateMachine() },
        telemetryProvider: @escaping () -> [LocalTelemetrySample] = { [] },
        sqliteProvider: @escaping () -> SQLiteLocalStore? = { nil },
        migrationProvider: @escaping () -> LocalMigrationReport? = { nil }
    ) {
        self.settingsStore = settingsStore
        self.workspace = workspace
        self.onSettingsChanged = onSettingsChanged
        self.onRerunTask = onRerunTask
        self.onFillTask = onFillTask
        self.onNewTask = onNewTask
        self.onOpenVoice = onOpenVoice
        self.onStopTask = onStopTask
        self.onResumeTask = onResumeTask
        self.currentTaskIDProvider = currentTaskIDProvider
        self.queueProvider = queueProvider
        self.telemetryProvider = telemetryProvider
        self.sqliteProvider = sqliteProvider
        self.migrationProvider = migrationProvider
    }

    func showOnboarding() {
        if onboarding == nil {
            onboarding = OnboardingWindowController(settingsStore: settingsStore) { [weak self] in
                self?.onSettingsChanged()
            }
        } else {
            onboarding?.restart()
        }
        onboarding?.show()
    }

    func showPermissions() {
        if permissions == nil {
            permissions = PermissionsWindowController(
                onCloseOnboarding: { [weak self] in
                    guard let self else { return }
                    _ = OnboardingState.markCompleted(store: self.settingsStore)
                    self.onSettingsChanged()
                },
                onOpenOnboarding: { [weak self] in self?.showOnboarding() }
            )
        }
        permissions?.show()
    }

    func showSettings(focusModelConfig: Bool = false) {
        if settings == nil {
            settings = SettingsWindowController(
                settingsStore: settingsStore,
                onChanged: { [weak self] in self?.onSettingsChanged() },
                onShowPermissions: { [weak self] in self?.showPermissions() },
                onReopenOnboarding: { [weak self] in self?.showOnboarding() }
            )
        } else {
            settings?.reload()
        }
        settings?.show(focusModelConfig: focusModelConfig)
    }

    var isLauncherVisible: Bool {
        launcher?.panel.isVisible == true
    }

    func showLauncher() {
        if launcher == nil {
            launcher = LauncherWindowController(
                workspace: workspace,
                onFillPrompt: { [weak self] prompt in self?.onFillTask(prompt) },
                onRerunPrompt: { [weak self] prompt in self?.onRerunTask(prompt) },
                onResumeTask: { [weak self] id in self?.onResumeTask(id) },
                onNewTask: { [weak self] in self?.onNewTask() },
                onOpenHistory: { [weak self] in self?.showHistory() },
                onOpenNotes: { [weak self] in self?.showNotes() },
                onOpenSettings: { [weak self] in self?.showSettings() },
                onOpenPermissions: { [weak self] in self?.showPermissions() }
            )
        } else {
            launcher?.reload()
        }
        launcher?.show()
    }

    func toggleLauncher() {
        if isLauncherVisible {
            launcher?.closeAction()
        } else {
            showLauncher()
        }
    }

    func showHistory() {
        if history == nil {
            history = HistoryWindowController(
                workspace: workspace,
                sqliteProvider: sqliteProvider,
                onRerun: { [weak self] task in self?.onRerunTask(task) },
                onResume: { [weak self] taskID in self?.onResumeTask(taskID) }
            )
        } else {
            history?.reload()
        }
        history?.show()
    }

    func showNotes() {
        if notes == nil {
            notes = NotesWindowController(
                workspace: workspace,
                alwaysOnTop: settingsStore.settings.notesAlwaysOnTop,
                onAlwaysOnTopChanged: { [weak self] value in
                    self?.settingsStore.update { $0.notesAlwaysOnTop = value }
                    self?.onSettingsChanged()
                },
                currentTaskIDProvider: { [weak self] in self?.currentTaskIDProvider() }
            )
        } else {
            notes?.reloadNotes()
        }
        notes?.show()
    }

    func showFeedback() {
        if feedback == nil {
            feedback = FeedbackWindowController(workspace: workspace)
        }
        feedback?.show()
    }

    func showDiagnostics() {
        if diagnostics == nil {
            diagnostics = DiagnosticsWindowController(
                workspace: workspace,
                queueProvider: queueProvider,
                telemetryProvider: telemetryProvider,
                sqliteProvider: sqliteProvider,
                migrationProvider: migrationProvider
            )
        } else {
            diagnostics?.reload()
        }
        diagnostics?.show()
    }

    func refreshQueue() {
        diagnostics?.reload()
    }

    func refreshHistory() {
        history?.reload()
        if isLauncherVisible {
            launcher?.reload()
        }
    }

    func applySettingsToWindows() {
        if let notes {
            let top = settingsStore.settings.notesAlwaysOnTop
            notes.panel.level = top ? NSWindow.Level.floating : NSWindow.Level.normal
            if top { notes.panel.orderFront(nil) } else { notes.panel.orderBack(nil) }
        }
        settings?.reload()
    }
}
