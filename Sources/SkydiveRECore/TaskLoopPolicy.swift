import Foundation

public struct FrameWaitPlan: Equatable, Sendable {
    public let shouldWait: Bool
    public let settle: TimeInterval
    public let timeout: TimeInterval

    public init(shouldWait: Bool, settle: TimeInterval, timeout: TimeInterval) {
        self.shouldWait = shouldWait
        self.settle = settle
        self.timeout = timeout
    }
}

/// 流式动作失败恢复策略（纯状态机）：
/// - 单条动作执行/解析失败在达到上限前转为反馈，允许同轮流后续命令或下一轮纠正；
/// - 成功动作清零连续失败计数；
/// - 安全阻断/模型安全停止直接返回停止结论，不进入可恢复计数；
/// - 连续失败达到上限才返回 exhausted，由上层结束任务。
public struct StreamActionFailureRecovery: Equatable, Sendable {
    public static let defaultMaxConsecutiveFailures = 3

    public enum Decision: Equatable, Sendable {
        case succeeded
        case recoverable(feedback: String, consecutiveFailures: Int)
        case exhausted(feedback: String, consecutiveFailures: Int)
        case blocked(String)
        case stopped(String)
    }

    public let maxConsecutiveFailures: Int
    public private(set) var consecutiveFailures: Int

    public init(maxConsecutiveFailures: Int = defaultMaxConsecutiveFailures) {
        self.maxConsecutiveFailures = max(1, maxConsecutiveFailures)
        self.consecutiveFailures = 0
    }

    public mutating func record(_ outcome: ExecutionOutcome, action: Action, step: Int) -> Decision {
        switch outcome {
        case .failed(let reason):
            return recordFailure(subject: action.name, reason: reason, step: step)
        case .blocked(let reason):
            return .blocked(reason)
        case .stopped(let reason):
            return .stopped(reason)
        case .executed, .dryRun, .done:
            consecutiveFailures = 0
            return .succeeded
        }
    }

    public mutating func recordParseError(message: String, step: Int) -> Decision {
        recordFailure(subject: "命令解析", reason: message, step: step)
    }

    public mutating func reset() {
        consecutiveFailures = 0
    }

    private mutating func recordFailure(subject: String, reason: String, step: Int) -> Decision {
        consecutiveFailures += 1
        let singleLine = reason
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limitedReason = singleLine.count > 200 ? String(singleLine.prefix(200)) + "…" : singleLine
        let detail = limitedReason.isEmpty ? subject : "\(subject)：\(limitedReason)"
        if consecutiveFailures >= maxConsecutiveFailures {
            let feedback = "第\(step)轮动作连续失败 \(consecutiveFailures)/\(maxConsecutiveFailures) 次，已停止任务：\(detail)。请检查命令格式、按键名和坐标后重新发起任务。"
            return .exhausted(feedback: feedback, consecutiveFailures: consecutiveFailures)
        }
        let feedback = "第\(step)轮\(detail)（连续失败 \(consecutiveFailures)/\(maxConsecutiveFailures)）。请根据错误纠正命令格式、按键名或坐标后再试，不要重复同一错误。"
        return .recoverable(feedback: feedback, consecutiveFailures: consecutiveFailures)
    }
}

/// 任务循环的等待/抓取策略（纯函数，便于离线测试）。
public enum TaskLoopPolicy {
    public static let axCaptureTimeoutMilliseconds = 600
    public static let axCaptureMaxNodes = 160
    public static let axCaptureMaxDepth = 8

    /// 关闭 AX 上下文时返回 nil，调用方直接跳过 AX 抓取（不再白等超时）。
    public static func axCaptureOptions(enabled: Bool, maxChars: Int) -> AXCaptureOptions? {
        guard enabled, maxChars > 0 else { return nil }
        return AXCaptureOptions(
            maxNodes: axCaptureMaxNodes,
            maxDepth: axCaptureMaxDepth,
            timeoutMilliseconds: axCaptureTimeoutMilliseconds,
            includeMenuBar: true
        )
    }

    /// 动作后是否需要等待界面变化/新帧。纯等待、只读、笔记、批注、done 等不需要阻塞等画面。
    public static func needsFrameChange(_ action: Action) -> Bool {
        switch action {
        case .click, .doubleClick, .rightClick, .middleClick, .clickCount, .clickAtCursor,
             .drag, .dragWithButton, .dragPath, .dragFromCursor, .scroll,
             .type, .key, .hold, .holdMouse,
             .confirmAction, .focus,
             .axPress, .axFocus, .axSetValue, .axSelect, .axShowMenu, .axConfirm, .axRaiseWindow:
            return true
        case .move, .moveRelative, .moveAxes, .release, .releaseMouse,
             .wait, .inspect,
             .clipboardRead, .clipboardWrite, .clipboardClear,
             .screenshotRegion,
             .drawArrow, .drawArrowStyled, .drawText, .drawTextStyled, .drawLine, .drawRect, .drawEllipse,
             .drawHighlight, .drawPath, .drawPlatter, .drawArc, .drawAngle, .drawInk, .drawBadge, .spotlight, .dimScreen,
             .undoAnnotation, .redoAnnotation, .removeAnnotation, .clearAnnotations, .clearAnnotationsOn, .invertScreen,
             .canvasOperation, .taskActivate, .taskDismiss,
             .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink,
             .axQuery, .axActions, .taskStopped, .done:
            return false
        }
    }

    /// 本轮是否执行过任何会改变界面的动作（点击、输入、按键、滚动、拖拽、AX 操作等）。
    /// 只要本轮存在这类动作，done 就不能在同一轮直接完成任务，必须进入下一轮看新截图确认。
    public static func hasInterfaceAction(_ actions: [Action]) -> Bool {
        actions.contains { needsFrameChange($0) }
    }

    /// 同轮 done 的处理结论：
    /// - complete：真正完成任务（或无动作的纯问答）；
    /// - deferUntilVerified：同轮有界面动作尚待下一轮截图确认，或加载/启动/等待等进度提示，继续观察；
    /// - waitForUser：确实需要用户处理（登录/验证码/确认/信息不足/长时间等待），暂停并保存断点，不标完成。
    public enum DoneDecision: Equatable, Sendable {
        case complete
        case deferUntilVerified(progress: String?)
        case waitForUser(reason: String)

        public var completesTask: Bool {
            if case .complete = self { return true }
            return false
        }
    }

    /// 加载/等待进度提示不再按轮数自动转“等待用户”：保留常量仅为旧调用/断点兼容。
    /// 进度提示会持续 defer 观察，直到画面出现完成证据、模型明确需要用户处理或用户停止。
    public static let maxProgressWaitRounds = Int.max
    public static let progressWaitTimeoutReason = "等待加载或启动时间较长，请确认当前界面状态后继续原任务"
    public static let waitForUserFallbackMessage = "等待您处理：请确认后继续原任务"

    private static let noUserWaitPatterns = [
        "无需登录", "无需手动登录", "不需要登录", "不需要您", "无需处理", "不需要处理"
    ]

    private static let userWaitPatterns = [
        "需您手动登录", "需要手动登录", "需手动登录", "请手动登录", "需要您登录", "需您登录",
        "请先登录", "请登录后", "先登录", "未登录", "没有登录", "还没登录", "尚未登录",
        "等待登录", "等待用户登录", "需要手机验证码", "需要验证码", "请输入验证码", "输入验证码",
        "需要短信验证", "需要您验证", "需要验证", "请验证", "需要您确认", "需要确认", "请确认",
        "请点击确认", "需要授权", "需要您授权", "需要权限", "需要您同意",
        "请说明要继续的具体任务", "请说明要继续", "请说明具体任务", "请明确任务", "请提供具体任务",
        "请告诉我您的任务", "信息不足", "任务不明确",
        "无法继续", "不能继续", "无法完成", "无法执行", "无法操作", "做不到",
        "需要用户", "需要您帮忙", "需要帮助", "需要人工", "请手动", "等待您", "等待用户",
        "未找到按钮", "找不到按钮", "未找到入口", "找不到入口",
        "need you", "need user", "need help", "manual login", "please log in", "please login",
        "log in required", "login required", "sign in required", "verification code", "captcha",
        "requires login", "requires verification", "requires confirmation", "requires your",
        "user action", "cannot continue", "can't continue", "unable to continue",
        "insufficient information", "please clarify", "please specify", "please provide",
        "waiting for user", "waiting for you", "action required", "confirmation required"
    ]

    private static let progressPatterns = [
        "正在启动", "启动中", "开始启动", "正在加载", "加载中", "等待加载", "等待启动",
        "正在等待", "等待中", "等待页面", "等待画面", "等待响应", "等待完成", "等待进入",
        "继续等待", "请等待", "请稍候", "请稍等", "稍后", "即将",
        "处理中", "正在处理", "正在打开", "正在进入", "正在初始化", "初始化中",
        "正在连接", "连接中", "正在缓冲", "缓冲中", "正在下载", "下载中",
        "正在更新", "更新中", "正在准备", "准备中",
        "尚未", "还未", "还没有", "未完成", "进行中", "继续观察", "稍后再试", "稍后再",
        "仍在加载", "仍在启动",
        "loading", "starting", "launching", "initializing", "waiting", "please wait",
        "in progress", "processing", "still loading", "not yet", "will continue",
        "continuing", "just a moment", "booting", "loading screen", "starting up"
    ]

    private static let completionEvidencePatterns = [
        "已完成", "任务完成", "每日任务完成", "全部完成", "完成全部", "全部做完",
        "奖励已领取", "已领取奖励", "领取成功", "已领取", "签到成功", "已完成今日",
        "all done", "completed", "finished", "reward claimed", "claimed"
    ]

    private static func normalized(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased().components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func containsAny(_ haystack: String, _ needles: [String]) -> Bool {
        needles.contains { haystack.contains($0) }
    }

    /// 任务是否要求“完成每日任务/日常委托”这类必须有实际完成证据的目标；纯提问/介绍类不要求完成证据。
    public static func requiresCompletionEvidence(task: String?) -> Bool {
        let t = normalized(task)
        guard !t.isEmpty else { return false }
        let mentionsGoal = t.contains("每日任务") || t.contains("日常任务") || t.contains("每日委托")
            || t.contains("daily task") || t.contains("daily quest") || t.contains("daily mission")
        guard mentionsGoal else { return false }
        let questionMarkers = [
            "?", "？", "是什么", "有什么", "有哪些", "怎么", "如何", "为什么", "多少", "吗",
            "介绍", "解释", "what", "how", "which", "why"
        ]
        if questionMarkers.contains(where: { t.contains($0) }) { return false }
        return true
    }

    public static func hasCompletionEvidence(_ message: String?) -> Bool {
        let m = normalized(message)
        guard !m.isEmpty else { return false }
        return containsAny(m, completionEvidencePatterns)
    }

    /// 消息是否明确需要用户介入/信息不足/无法继续。
    public static func isUserWaitMessage(_ message: String?) -> Bool {
        let m = normalized(message)
        guard !m.isEmpty else { return false }
        if containsAny(m, noUserWaitPatterns) { return false }
        return containsAny(m, userWaitPatterns)
    }

    /// 消息是否只是加载/启动/等待等进度状态（不是完成）；对“完成每日任务”目标，缺少完成证据也按未完成进度处理。
    public static func isProgressMessage(_ message: String?, task: String? = nil) -> Bool {
        if isUserWaitMessage(message) { return false }
        let m = normalized(message)
        if containsAny(m, progressPatterns) { return true }
        if requiresCompletionEvidence(task: task), !hasCompletionEvidence(message) { return true }
        return false
    }

    public static func waitForUserDisplayMessage(for reason: String?) -> String {
        let cleaned = FinalReplyText.normalize(reason ?? "")
        guard !cleaned.isEmpty else { return waitForUserFallbackMessage }
        if cleaned.hasPrefix("等待您") || cleaned.hasPrefix("等待用户") { return cleaned }
        let limited = cleaned.count > 120 ? String(cleaned.prefix(120)) + "…" : cleaned
        return "等待您处理：" + limited
    }

    public static func doneDecision(
        priorActions: [Action],
        message: String?,
        task: String? = nil,
        consecutiveProgressRounds: Int = 0
    ) -> DoneDecision {
        // 同轮有界面动作：保持既有“必须等下一轮截图确认”规则，不直接完成。
        if hasInterfaceAction(priorActions) {
            return .deferUntilVerified(progress: message)
        }
        if isUserWaitMessage(message) {
            let cleaned = FinalReplyText.normalize(message ?? "")
            return .waitForUser(reason: cleaned.isEmpty ? "需要您处理后再继续" : cleaned)
        }
        if isProgressMessage(message, task: task) {
            // 默认不因加载/启动轮数打断任务；仅保留真正需要用户介入的 waitForUser 分支。
            return .deferUntilVerified(progress: message)
        }
        return .complete
    }

    /// 已取消“连续画面无变化自动暂停”。保留函数仅为旧调用/测试兼容，始终返回 Int.max。
    public static func unchangedRoundsBeforePause(maxSteps: Int) -> Int {
        Int.max
    }

    /// 已取消“连续画面无变化自动暂停”：无论连续多少轮无变化都继续观察，不因画面暂时不变中断任务。
    public static func shouldPauseAfterUnchanged(
        consecutiveUnchangedRounds: Int,
        maxSteps: Int,
        progressWaitActive: Bool = false
    ) -> Bool {
        false
    }

    /// 交互动作之后显式 wait 达到该时长，已为界面刷新留出稳定时间，不再额外阻塞等帧。
    public static let explicitWaitSkipFrameWaitMs = 500

    public static func frameWaitPlan(for actions: [Action], maxSteps: Int = 1) -> FrameWaitPlan {
        let uiActions = actions.filter { needsFrameChange($0) }
        guard !uiActions.isEmpty else {
            return FrameWaitPlan(shouldWait: false, settle: 0, timeout: 0)
        }
        // 模型已在本轮动作之后显式 wait（如 click + wait 800ms/1500ms）：下一轮直接取新鲜帧，避免再空等 1.5s。
        if let lastUIIndex = actions.lastIndex(where: { needsFrameChange($0) }) {
            let after = actions[actions.index(after: lastUIIndex)...]
            let waitedMs = after.reduce(0) { sum, action in
                if case .wait(let ms) = action { return sum + max(0, ms) }
                return sum
            }
            if waitedMs >= explicitWaitSkipFrameWaitMs {
                return FrameWaitPlan(shouldWait: false, settle: 0, timeout: 0)
            }
        }
        let slow: Set<String> = ["drag_path", "confirm", "focus", "ax_show_menu", "ax_raise_window"]
        let hasSlow = uiActions.contains { slow.contains($0.name) }
        let unlimited = TaskStepBudget.isUnlimited(maxSteps)
        if hasSlow {
            return FrameWaitPlan(shouldWait: true, settle: 0.18, timeout: unlimited ? 2.0 : 1.2)
        }
        return FrameWaitPlan(shouldWait: true, settle: 0.12, timeout: unlimited ? 1.5 : 0.8)
    }

    /// 因“动作后显式 wait>=500ms”而跳过等帧时，下一轮必须要求流序号严格更新，避免低 fps 下复用动作前旧帧。
    public static func requiresNewerFrameAfterSkipFrameWait(for actions: [Action]) -> Bool {
        guard hasInterfaceAction(actions) else { return false }
        return !frameWaitPlan(for: actions).shouldWait
    }

    /// 不等待界面变化时，下一轮取帧要求更新的画面，避免复用旧帧；stream 不可用时仍会回退单帧抓屏。
    public static func frameAcquisitionPlan(for actions: [Action], config: ContinuousCaptureConfig) -> (maxAge: TimeInterval, timeout: TimeInterval) {
        let plan = frameWaitPlan(for: actions)
        if plan.shouldWait {
            return (maxAge: 1.0, timeout: 0.75)
        }
        let interval = max(0.1, config.frameInterval)
        let maxAge = max(0.2, min(0.6, interval * 1.5))
        return (maxAge: maxAge, timeout: 0.25)
    }
}
