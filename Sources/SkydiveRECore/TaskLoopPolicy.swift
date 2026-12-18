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
        case .click, .doubleClick, .rightClick, .middleClick, .clickCount,
             .drag, .dragPath, .scroll,
             .type, .key, .hold, .holdMouse,
             .confirmAction, .focus,
             .axPress, .axFocus, .axSetValue, .axSelect, .axShowMenu, .axConfirm, .axRaiseWindow:
            return true
        case .move, .moveRelative, .release, .releaseMouse,
             .wait, .inspect,
             .clipboardRead, .clipboardWrite, .clipboardClear,
             .screenshotRegion,
             .drawArrow, .drawArrowStyled, .drawText, .drawTextStyled, .drawLine, .drawRect, .drawEllipse,
             .drawHighlight, .drawPath, .drawBadge, .spotlight, .dimScreen,
             .undoAnnotation, .redoAnnotation, .removeAnnotation, .clearAnnotations, .invertScreen,
             .noteList, .noteRead, .noteWrite, .noteAppend, .noteLink,
             .axQuery, .axActions, .done:
            return false
        }
    }

    public static func frameWaitPlan(for actions: [Action]) -> FrameWaitPlan {
        let uiActions = actions.filter { needsFrameChange($0) }
        guard !uiActions.isEmpty else {
            return FrameWaitPlan(shouldWait: false, settle: 0, timeout: 0)
        }
        let slow: Set<String> = ["drag_path", "confirm", "focus", "ax_show_menu", "ax_raise_window"]
        let hasSlow = uiActions.contains { slow.contains($0.name) }
        if hasSlow {
            return FrameWaitPlan(shouldWait: true, settle: 0.18, timeout: 1.2)
        }
        return FrameWaitPlan(shouldWait: true, settle: 0.12, timeout: 0.8)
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
