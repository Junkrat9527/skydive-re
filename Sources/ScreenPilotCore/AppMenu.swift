import Foundation

/// 菜单栏 / Dock 菜单共用命令（纯逻辑，便于离线断言动作路由，不依赖 AppKit）。
public enum AppMenuCommand: String, CaseIterable, Sendable {
    case resumeInterrupted
    case showHideComposer
    case newTask
    case showHideLauncher
    case openLauncher
    case talkToSkydive
    case pauseTask
    case resumeTask
    case stopTask
    case toggleRecording
    case toggleInkCapture
    case openHistory
    case openNotes
    case openModelConfig
    case openSettings
    case openPermissions
    case openFeedback
    case openDiagnostics
    case quit

    /// 菜单点击最终落到 OverlayController 的哪类副作用。
    public var effect: AppMenuEffect {
        switch self {
        case .resumeInterrupted: return .resumeInterrupted
        case .showHideComposer: return .toggleComposer
        case .newTask: return .newTask
        case .showHideLauncher: return .toggleLauncher
        case .openLauncher: return .openLauncher
        case .talkToSkydive: return .toggleVoice
        case .pauseTask: return .pauseTask
        case .resumeTask: return .resumeTask
        case .stopTask: return .stopTask
        case .toggleRecording: return .toggleRecording
        case .toggleInkCapture: return .toggleInkCapture
        case .openHistory: return .openHistory
        case .openNotes: return .openNotes
        case .openModelConfig: return .openModelConfig
        case .openSettings: return .openSettings
        case .openPermissions: return .openPermissions
        case .openFeedback: return .openFeedback
        case .openDiagnostics: return .openDiagnostics
        case .quit: return .quit
        }
    }
}

public enum AppMenuEffect: Equatable, Sendable {
    case resumeInterrupted
    case toggleComposer
    case newTask
    case toggleLauncher
    case openLauncher
    case toggleVoice
    case pauseTask
    case resumeTask
    case stopTask
    case toggleRecording
    case toggleInkCapture
    case openHistory
    case openNotes
    case openModelConfig
    case openSettings
    case openPermissions
    case openFeedback
    case openDiagnostics
    case quit
}

/// 动态菜单状态：全部由运行态注入，目录本身不读全局/用户文件。
public struct AppMenuState: Equatable, Sendable {
    public var hasRecoveryCheckpoint: Bool
    public var composerVisible: Bool
    public var launcherVisible: Bool
    public var voiceBusy: Bool
    public var running: Bool
    public var paused: Bool
    public var recording: Bool
    public var inkCapturing: Bool
    public var launcherShortcutDisplay: String

    public init(
        hasRecoveryCheckpoint: Bool = false,
        composerVisible: Bool = true,
        launcherVisible: Bool = false,
        voiceBusy: Bool = false,
        running: Bool = false,
        paused: Bool = false,
        recording: Bool = false,
        inkCapturing: Bool = false,
        launcherShortcutDisplay: String = ""
    ) {
        self.hasRecoveryCheckpoint = hasRecoveryCheckpoint
        self.composerVisible = composerVisible
        self.launcherVisible = launcherVisible
        self.voiceBusy = voiceBusy
        self.running = running
        self.paused = paused
        self.recording = recording
        self.inkCapturing = inkCapturing
        self.launcherShortcutDisplay = launcherShortcutDisplay
    }
}

/// 单个菜单项的描述（nil command 表示分隔线）。
public struct AppMenuItemSpec: Equatable, Sendable {
    public let command: AppMenuCommand?
    public let title: String
    public let isEnabled: Bool

    public var isSeparator: Bool { command == nil }

    public init(command: AppMenuCommand?, title: String, isEnabled: Bool) {
        self.command = command
        self.title = title
        self.isEnabled = isEnabled
    }

    public static let separator = AppMenuItemSpec(command: nil, title: "", isEnabled: false)
}

/// 菜单栏与 Dock 菜单的单一事实来源：文案中文一致、顺序固定、动作映射可测。
public enum AppMenuCatalog {
    /// 状态栏菜单命令顺序；nil 为分隔线。
    public static let statusMenuCommands: [AppMenuCommand?] = [
        .resumeInterrupted,
        .showHideComposer,
        .newTask,
        .showHideLauncher,
        .talkToSkydive,
        .pauseTask,
        .resumeTask,
        .stopTask,
        .toggleRecording,
        .toggleInkCapture,
        nil,
        .openHistory,
        .openNotes,
        .openModelConfig,
        .openSettings,
        .openPermissions,
        .openFeedback,
        .openDiagnostics,
        nil,
        .quit
    ]

    /// Dock 菜单常用动作（右键 Dock 图标弹出，不改变 .accessory 激活策略）。
    public static let dockCommands: [AppMenuCommand] = [
        .newTask,
        .openLauncher,
        .openHistory,
        .openSettings,
        .quit
    ]

    public static let statusMenu: [AppMenuItemSpec] = statusMenuCommands.map { command in
        guard let command else { return .separator }
        return AppMenuItemSpec(
            command: command,
            title: staticTitle(for: command),
            isEnabled: true
        )
    }

    public static let dockMenu: [AppMenuItemSpec] = {
        var items: [AppMenuItemSpec] = dockCommands.map { command in
            AppMenuItemSpec(command: command, title: staticTitle(for: command), isEnabled: true)
        }
        if let quitIndex = items.firstIndex(where: { $0.command == .quit }), quitIndex > 0 {
            items.insert(.separator, at: quitIndex)
        }
        return items
    }()

    public static func staticTitle(for command: AppMenuCommand) -> String {
        switch command {
        case .resumeInterrupted: return "恢复中断的任务"
        case .showHideComposer: return "显示输入框"
        case .newTask: return "新建任务"
        case .showHideLauncher: return "显示启动面板"
        case .openLauncher: return "打开启动面板"
        case .talkToSkydive: return "开始说话（按住 Ctrl + Shift）"
        case .pauseTask: return "暂停任务"
        case .resumeTask: return "继续任务"
        case .stopTask: return "停止任务"
        case .toggleRecording: return "开始录制"
        case .toggleInkCapture: return "开始桌面手绘"
        case .openHistory: return "历史记录…"
        case .openNotes: return "笔记…"
        case .openModelConfig: return SettingsUILayout.modelMenuTitle
        case .openSettings: return "设置…"
        case .openPermissions: return "权限引导…"
        case .openFeedback: return "发送反馈…"
        case .openDiagnostics: return "连接日志…"
        case .quit: return "退出 ScreenPilot"
        }
    }

    public static func title(for command: AppMenuCommand, state: AppMenuState) -> String {
        switch command {
        case .showHideComposer:
            return state.composerVisible ? "隐藏输入框" : "显示输入框"
        case .showHideLauncher:
            return state.launcherVisible ? "隐藏启动面板" : "显示启动面板"
        case .talkToSkydive:
            if state.voiceBusy { return "取消语音连接" }
            let shortcut = state.launcherShortcutDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = "开始说话（按住 Ctrl + Shift）"
            return shortcut.isEmpty ? base : "\(base) / \(shortcut)"
        case .toggleRecording:
            return state.recording ? "停止录制" : "开始录制"
        case .toggleInkCapture:
            return state.inkCapturing ? "结束桌面手绘" : "开始桌面手绘"
        default:
            return staticTitle(for: command)
        }
    }

    public static func isEnabled(for command: AppMenuCommand, state: AppMenuState) -> Bool {
        switch command {
        case .resumeInterrupted:
            return state.hasRecoveryCheckpoint && !state.running
        case .pauseTask:
            return state.running && !state.paused
        case .resumeTask:
            return state.running && state.paused
        case .stopTask:
            return state.running
        default:
            return true
        }
    }

    public static func items(for commands: [AppMenuCommand?], state: AppMenuState) -> [AppMenuItemSpec] {
        commands.map { command in
            guard let command else { return .separator }
            return AppMenuItemSpec(
                command: command,
                title: title(for: command, state: state),
                isEnabled: isEnabled(for: command, state: state)
            )
        }
    }

    public static func statusItems(state: AppMenuState) -> [AppMenuItemSpec] {
        items(for: statusMenuCommands, state: state)
    }

    public static func dockItems(state: AppMenuState) -> [AppMenuItemSpec] {
        var items: [AppMenuItemSpec] = dockCommands.map { command in
            AppMenuItemSpec(
                command: command,
                title: title(for: command, state: state),
                isEnabled: isEnabled(for: command, state: state)
            )
        }
        if let quitIndex = items.firstIndex(where: { $0.command == .quit }), quitIndex > 0 {
            items.insert(.separator, at: quitIndex)
        }
        return items
    }

    /// 菜单栏必须包含的入口（用于防回退断言）。
    public static let requiredStatusCommands: [AppMenuCommand] = [
        .resumeInterrupted, .showHideComposer, .newTask, .showHideLauncher,
        .talkToSkydive, .pauseTask, .resumeTask, .stopTask, .toggleRecording, .toggleInkCapture,
        .openHistory, .openNotes, .openModelConfig, .openSettings, .openPermissions, .quit
    ]
}
