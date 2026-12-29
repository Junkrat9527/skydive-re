import Foundation
import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics

public struct PermissionStatus: Sendable, Equatable {
    public let screenRecording: Bool
    public let accessibility: Bool
    public let postEvents: Bool
    public let microphone: String

    public init(screenRecording: Bool, accessibility: Bool, postEvents: Bool, microphone: String) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.postEvents = postEvents
        self.microphone = microphone
    }

    public var screenRecordingText: String { screenRecording ? "已授权" : "未授权" }
    public var accessibilityText: String { accessibility ? "已授权" : "未授权" }
    public var postEventsText: String { postEvents ? "已授权" : "未授权" }
    public var microphoneGranted: Bool { microphone == "已授权" || microphone == "Allowed" }
}

/// 权限引导项类型（逐项引导；Full Disk Access 无法用公开 API 检测）。
public enum PermissionKind: String, CaseIterable, Sendable {
    case screenRecording
    case accessibility
    case microphone
    case inputMonitoring
    case fullDiskAccess
}

/// 系统输入监控（全局键盘监听 / listen-only event tap）是否能无弹窗安装。
public enum SystemInputAuthorization {
    /// 纯逻辑：输入监控或辅助功能任一已授权，即可注册全局输入监听；两者都未授权时不安装，
    /// 避免启动/刷新时反复触发 macOS TCC 弹窗。
    public static func canInstallGlobalInputMonitors(
        inputMonitoringAuthorized: Bool,
        accessibilityAuthorized: Bool
    ) -> Bool {
        inputMonitoringAuthorized || accessibilityAuthorized
    }

    /// 仅做无弹窗预检，不调用任何 request API。
    public static var isAuthorizedForGlobalInput: Bool {
        canInstallGlobalInputMonitors(
            inputMonitoringAuthorized: CGPreflightListenEventAccess(),
            accessibilityAuthorized: AXIsProcessTrusted()
        )
    }
}

/// 用户主动点击权限按钮时的决策（纯逻辑状态机，可离线自测）。
public enum PermissionPromptDecision: Equatable, Sendable {
    /// 已授权：只刷新状态，不请求也不打开设置。
    case alreadyGranted
    /// 本次会话首次请求：调用一次系统 request API。
    case requestSystemPrompt
    /// 本次会话已请求过或系统已拒绝/受限：不再触发 TCC，只打开系统设置入口。
    case openSystemSettings
    /// 没有公开请求 API（Full Disk Access）：只打开系统设置。
    case manualSystemSettings
}

/// 同一进程会话内的权限请求防抖状态机：
/// - 启动、定时刷新只调用无弹窗的 `PermissionService.status()`，不会经过这里；
/// - 用户主动点击某个权限按钮时，同一权限本会话最多请求一次系统弹窗；
/// - 再次点击或已被拒绝时只返回「打开系统设置」，不重复调用 request API。
public struct PermissionPromptPolicy: Equatable, Sendable {
    public private(set) var promptedKinds: Set<PermissionKind>

    public init(promptedKinds: Set<PermissionKind> = []) {
        self.promptedKinds = promptedKinds
    }

    public mutating func decide(
        for kind: PermissionKind,
        status: PermissionStatus,
        inputMonitoringAuthorized: Bool
    ) -> PermissionPromptDecision {
        switch kind {
        case .fullDiskAccess:
            return .manualSystemSettings
        case .screenRecording:
            if status.screenRecording { return .alreadyGranted }
            return consumePromptIfNeeded(for: kind)
        case .accessibility:
            if status.accessibility { return .alreadyGranted }
            return consumePromptIfNeeded(for: kind)
        case .inputMonitoring:
            if inputMonitoringAuthorized { return .alreadyGranted }
            return consumePromptIfNeeded(for: kind)
        case .microphone:
            if status.microphoneGranted { return .alreadyGranted }
            // 仅 notDetermined 允许请求一次；denied/restricted 只引导到系统设置。
            guard status.microphone == "未请求" else { return .openSystemSettings }
            return consumePromptIfNeeded(for: kind)
        }
    }

    public func hasPrompted(_ kind: PermissionKind) -> Bool {
        promptedKinds.contains(kind)
    }

    private mutating func consumePromptIfNeeded(for kind: PermissionKind) -> PermissionPromptDecision {
        if promptedKinds.contains(kind) { return .openSystemSettings }
        promptedKinds.insert(kind)
        return .requestSystemPrompt
    }
}

/// 权限面板与引导页共享的会话级状态，防止两个窗口对同一权限重复触发 TCC 弹窗。
public final class PermissionPromptSession: @unchecked Sendable {
    public static let shared = PermissionPromptSession()
    private let lock = NSLock()
    private var policy = PermissionPromptPolicy()

    private init() {}

    public func decide(
        for kind: PermissionKind,
        status: PermissionStatus,
        inputMonitoringAuthorized: Bool
    ) -> PermissionPromptDecision {
        lock.lock()
        defer { lock.unlock() }
        return policy.decide(
            for: kind,
            status: status,
            inputMonitoringAuthorized: inputMonitoringAuthorized
        )
    }

    public var promptedKinds: Set<PermissionKind> {
        lock.lock()
        defer { lock.unlock() }
        return policy.promptedKinds
    }

    public func reset() {
        lock.lock()
        policy = PermissionPromptPolicy()
        lock.unlock()
    }
}

/// 权限按钮的非模态应用内说明文案（不弹系统框）。
public enum PermissionPromptFeedback {
    public static func message(for kind: PermissionKind, decision: PermissionPromptDecision) -> String {
        let name = PermissionGuide.displayName(for: kind)
        switch decision {
        case .alreadyGranted:
            return "「\(name)」已授权，无需再次请求。"
        case .requestSystemPrompt:
            return "已向系统请求一次「\(name)」权限（本次会话不会重复请求/弹窗）。若系统提示仍在等待请直接处理；若未出现或此前已拒绝，请再次点击按钮打开系统设置手动开启。"
        case .openSystemSettings:
            return "「\(name)」本次会话已请求过，或系统已拒绝/受限：不会再次弹窗。已打开系统设置，请手动开启后返回。"
        case .manualSystemSettings:
            return "「\(name)」没有公开请求 API，只能手动开启：已打开系统设置，请勾选 SkydiveRE.app。"
        }
    }
}

public struct PermissionGuideItem: Equatable, Sendable {
    public let kind: PermissionKind
    public let title: String
    public let detail: String
    public let statusText: String
    /// true=已授权，false=未授权/未请求，nil=需用户在系统设置手动确认（Full Disk Access）。
    public let granted: Bool?
    public let actionTitle: String
    public let settingsURLString: String
    public let requiresManualSystemSettings: Bool

    public init(
        kind: PermissionKind,
        title: String,
        detail: String,
        statusText: String,
        granted: Bool?,
        actionTitle: String,
        settingsURLString: String,
        requiresManualSystemSettings: Bool
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.statusText = statusText
        self.granted = granted
        self.actionTitle = actionTitle
        self.settingsURLString = settingsURLString
        self.requiresManualSystemSettings = requiresManualSystemSettings
    }
}

public enum PermissionGuide {
    /// macOS 15 系统设置深链（Full Disk Access）。
    public static let fullDiskAccessURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    public static let screenRecordingURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    public static let accessibilityURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    public static let microphoneURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    public static let inputMonitoringURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"

    public static let fullDiskAccessNote = "完全磁盘访问权限（Full Disk Access）为可选项，仅当任务需要读取桌面、文稿、下载、邮件或其他应用数据时才需要。macOS 没有公开 API 查询或请求完全磁盘访问权限，因此 Skydive RE 无法检测该权限，也不会伪造状态——请在系统设置中手动为 SkydiveRE.app 开启。"

    public static let cliFullDiskAccessNote = "完全磁盘访问权限（Full Disk Access，可选）：仅任务需要读取桌面/文稿/下载/邮件等受保护文件夹时需要。macOS 没有公开查询/请求 API，本程序不伪造状态，请在 系统设置 → 隐私与安全性 → 完全磁盘访问权限 手动开启 SkydiveRE.app。"

    public static let shortcutGuideText = "按住 Ctrl + Shift 说话，松开后发送任务\n停止快捷键：停止当前任务\n连按两次 Escape：紧急停止\nTTS 语音回复可选（默认仅关键回复 / 总是 / 关闭）\n实时动作在本地 SafetyGate 检查后直接执行。本地 Guardian 安全复核（不调用 OpenAI 服务）会阻断明显破坏性动作，或对高风险动作仅确认一次；普通动作不逐次确认。"

    public static let onboardingResetNote = "重新打开引导只清除应用内的引导完成标记并重新打开多步引导，不会重置 macOS TCC 权限——这些权限请在 系统设置 → 隐私与安全性 中手动修改。"

    public static func url(for kind: PermissionKind) -> URL? {
        URL(string: urlString(for: kind))
    }

    public static func displayName(for kind: PermissionKind) -> String {
        switch kind {
        case .screenRecording: return "屏幕录制"
        case .accessibility: return "辅助功能"
        case .microphone: return "麦克风"
        case .inputMonitoring: return "输入监控"
        case .fullDiskAccess: return "完全磁盘访问权限"
        }
    }

    public static func urlString(for kind: PermissionKind) -> String {
        switch kind {
        case .screenRecording: return screenRecordingURLString
        case .accessibility: return accessibilityURLString
        case .microphone: return microphoneURLString
        case .inputMonitoring: return inputMonitoringURLString
        case .fullDiskAccess: return fullDiskAccessURLString
        }
    }

    public static func items(status: PermissionStatus, inputMonitoringAuthorized: Bool) -> [PermissionGuideItem] {
        let micGranted = status.microphoneGranted
        let micStatus: String
        if micGranted {
            micStatus = "已允许"
        } else if status.microphone == "未请求" {
            micStatus = "未请求"
        } else {
            micStatus = "未允许"
        }
        return [
            PermissionGuideItem(
                kind: .screenRecording,
                title: "允许屏幕录制以查看屏幕",
                detail: "Skydive RE 需要查看你的屏幕来帮助你使用 Mac。",
                statusText: status.screenRecording ? "已允许" : "未允许",
                granted: status.screenRecording,
                actionTitle: "打开系统设置",
                settingsURLString: screenRecordingURLString,
                requiresManualSystemSettings: false
            ),
            PermissionGuideItem(
                kind: .accessibility,
                title: "允许辅助功能以控制 Mac",
                detail: "同意后允许 Skydive RE 使用公开的辅助功能 API 进行控件树查询、AX 操作、点击、输入和窗口聚焦。密码/安全输入框内容会被脱敏，绝不返回。",
                statusText: status.accessibility ? "已允许" : "未允许",
                granted: status.accessibility,
                actionTitle: "打开系统设置",
                settingsURLString: accessibilityURLString,
                requiresManualSystemSettings: false
            ),
            PermissionGuideItem(
                kind: .microphone,
                title: "麦克风访问",
                detail: "Skydive RE 使用麦克风，让你可以通过语音控制 Mac。",
                statusText: micStatus,
                granted: micGranted,
                actionTitle: "允许麦克风访问",
                settingsURLString: microphoneURLString,
                requiresManualSystemSettings: false
            ),
            PermissionGuideItem(
                kind: .inputMonitoring,
                title: "允许输入监控以使用 Ctrl + Shift 和物理输入接管",
                detail: "让 Skydive RE 在后台接收 Ctrl + Shift 按键事件，并在检测到物理键盘、鼠标和滚轮输入时接管当前任务：打断本轮、释放按住的键鼠并等待新画面。",
                statusText: inputMonitoringAuthorized ? "已允许" : "未允许",
                granted: inputMonitoringAuthorized,
                actionTitle: "请求输入监控",
                settingsURLString: inputMonitoringURLString,
                requiresManualSystemSettings: false
            ),
            PermissionGuideItem(
                kind: .fullDiskAccess,
                title: "允许完全磁盘访问（可选，用于受保护文件夹）",
                detail: fullDiskAccessNote,
                statusText: "需手动检查",
                granted: nil,
                actionTitle: "打开系统设置",
                settingsURLString: fullDiskAccessURLString,
                requiresManualSystemSettings: true
            )
        ]
    }

    public static func manualFullDiskAccessCLILine() -> String {
        "Full Disk Access（完全磁盘访问权限）: 需手动在系统设置开启（无公开查询 API，不伪造状态）\n  说明: \(cliFullDiskAccessNote)\n  打开设置: \(fullDiskAccessURLString)"
    }
}

public enum PermissionService {
    public static func status() -> PermissionStatus {
        let mic: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = "已授权"
        case .denied: mic = "已拒绝"
        case .restricted: mic = "受限制"
        case .notDetermined: mic = "未请求"
        @unknown default: mic = "未知"
        }
        return PermissionStatus(
            screenRecording: CGPreflightScreenCaptureAccess(),
            accessibility: AXIsProcessTrusted(),
            postEvents: CGPreflightPostEventAccess(),
            microphone: mic
        )
    }

    @discardableResult
    public static func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @discardableResult
    public static func requestAccessibility() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func requestMicrophone() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    public static func openScreenRecordingSettings() {
        openSettings("Privacy_ScreenCapture")
    }

    public static func openAccessibilitySettings() {
        openSettings("Privacy_Accessibility")
    }

    public static func openMicrophoneSettings() {
        openSettings("Privacy_Microphone")
    }

    public static func openInputMonitoringSettings() {
        openSettings("Privacy_ListenEvent")
    }

    /// Full Disk Access 没有公开请求 API：这里只打开对应系统设置面板，由用户手动开启。
    public static func openFullDiskAccessSettings() {
        if let url = PermissionGuide.url(for: .fullDiskAccess) {
            NSWorkspace.shared.open(url)
        }
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func formattedStatus() -> String {
        let status = status()
        return """
        权限状态（macOS 15 公开 API 预检）：
          - 屏幕录制 (ScreenCaptureKit / CGPreflightScreenCaptureAccess): \(status.screenRecordingText)
          - 辅助功能 (AXIsProcessTrusted): \(status.accessibilityText)
          - 键鼠事件注入 (CGPreflightPostEventAccess): \(status.postEventsText)
          - 麦克风 (AVCaptureDevice): \(status.microphone)
          - 完全磁盘访问权限 (Full Disk Access): 需手动在系统设置确认（macOS 无公开查询/请求 API，不伪造检测；可选，仅读取受保护文件夹时需要）
        说明：
          - 屏幕录制用于抓取屏幕帧；未授权时 `capture`/`run` 无法截图。
          - 辅助功能/事件注入只在真实执行（非 --dry-run）动作时需要；--dry-run 不需要。
          - 麦克风仅语音输入需要；语音识别可在 设置 → 语音识别（ASR） 选择关闭/系统语音/整段 HTTP/流式 WS。仅选择“macOS 系统语音识别”并使用语音时才会请求语音识别权限；未配置或不可用会自动降级为手输文字。
          - 语音不可用时自动降级为手输文字，不影响其他功能。
          - 完全磁盘访问权限（可选）：如任务需读取桌面/文稿/下载/邮件等受保护目录，请在 系统设置 → 隐私与安全性 → 完全磁盘访问权限 手动勾选 SkydiveRE.app；深链 \(PermissionGuide.fullDiskAccessURLString)。本程序不尝试绕过 TCC。
        """
    }
}
