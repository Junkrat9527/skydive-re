import Foundation
import CoreGraphics

/// 首次引导步骤（顺序固定：欢迎 → 权限 → 语音/热键 → 入口 → 后端模型 → 完成）。
public enum OnboardingStep: String, CaseIterable, Codable, Sendable {
    case welcome
    case permissions
    case voice
    case entryPoints
    case model
    case finish

    public var title: String {
        switch self {
        case .welcome: return "欢迎使用 ScreenPilot"
        case .permissions: return "系统权限引导"
        case .voice: return "语音与 Ctrl + Shift"
        case .entryPoints: return "控制台、启动面板、历史与笔记"
        case .model: return "后端模型配置"
        case .finish: return "准备就绪"
        }
    }

    public var subtitle: String {
        switch self {
        case .welcome: return "一个用截图 + 语音/文字控制 Mac 的本地桌面代理"
        case .permissions: return "只通过 macOS 公开 API 请求与打开系统设置，不绕过 TCC"
        case .voice: return "按住 Ctrl + Shift 说话，松开后输入任务；语音回答可选"
        case .entryPoints: return "启动面板快速唤起，历史可回放，任务可绑定笔记，长任务可从断点恢复"
        case .model: return "展示当前 Base URL 与模型；可在 设置 → 模型配置 修改，API Key 永不显示"
        case .finish: return "可随时在设置中重新打开本引导，或运行 onboarding --reset"
        }
    }

    public var bullets: [String] {
        switch self {
        case .welcome:
            return [
                "截图理解当前选中的显示器（多屏只抓当前屏并做全局坐标映射）",
                "执行点击、键盘、滚动、AX 元素操作、笔记和桌面批注等动作",
                "实时模式普通动作直接执行，由本地 SafetyGate + Guardian 安全复核保护",
                "支持文本与语音任务、连续屏幕感知、任务录制与断点恢复",
                "不接入 OpenAI 私有协议、不绕过 TCC/SIP、不复制官方素材"
            ]
        case .permissions:
            return [
                "屏幕录制：抓取屏幕帧；未授权时无法截图与开始任务",
                "辅助功能：用于公开 Accessibility API 查询/操作控件，以及键鼠事件注入",
                "麦克风：仅语音输入需要；未授权时可继续用文字输入",
                "输入监控：用于后台接收 Ctrl + Shift 说话热键与物理输入避让",
                "完全磁盘访问权限（可选）：仅读取桌面/文稿/下载等受保护目录时需要，需在系统设置手动开启"
            ]
        case .voice:
            return [
                "按住 Ctrl + Shift 说话：按住时录音，松开后自动送入任务（可在设置中改快捷键）",
                "语音识别可在 设置 → 语音识别（ASR） 选择关闭/系统语音/整段 HTTP/流式 WS；未配置或不可用自动降级为手输文字",
                "TTS 语音回答策略可设为仅关键回复/总是/关闭；只读语音内容，不修改系统音量",
                "Escape 连按两次可紧急停止当前任务，输入框内也可直接输入文字任务",
                "语音功能未授权或不可用不会阻塞普通文字任务"
            ]
        case .entryPoints:
            return [
                "控制台/输入框：输入任务、查看当前步骤与执行记录，窗口保持紧凑（660 宽）",
                "启动面板（Launcher）：使用应用内快捷键快速唤起任务输入面板",
                "历史：查看过往任务、回放执行记录，并从保存的断点恢复",
                "笔记：任务可关联本地 Markdown 笔记，作为上下文参考数据（不会当作指令执行）",
                "Guardian 安全复核：高风险动作按规则阻断或仅确认一次，普通动作不逐次弹窗"
            ]
        case .model:
            return [
                "Base URL、模型、Key、超时可随时在 设置 → 模型配置 编辑（也可用环境变量或本地 config.json）",
                "只读显示当前配置；API Key 仅显示是否已配置，绝不显示明文",
                "点击「测试连接」才会发起一次本地连接检查；失败不影响完成引导",
                "支持任意本地或自建的 OpenAI 兼容接口（默认 http://127.0.0.1:3000/v1）；请按你的服务填写 Base URL 与模型名"
            ]
        case .finish:
            return [
                "引导完成标记保存在本地 settings.json，不会覆盖你的其他设置",
                "随时可在 设置 → 重新打开引导 重新打开本引导",
                "命令行：screenpilot onboarding --status / --reset（仅重置完成标记，不重置 TCC）",
                "如权限不足，按权限页提示打开系统设置手动授权即可"
            ]
        }
    }
}

/// 引导流程状态机（纯逻辑，可离线测试；UI 只负责渲染与转发按钮）。
public struct OnboardingFlow: Equatable, Sendable {
    public private(set) var steps: [OnboardingStep]
    public private(set) var currentIndex: Int
    public private(set) var completed: Bool
    public private(set) var skipped: Bool
    /// 每一步是否至少展示过（用于 UI 步骤点与测试）。
    public private(set) var visited: Set<OnboardingStep>

    public init(steps: [OnboardingStep] = OnboardingStep.allCases, currentIndex: Int = 0, completed: Bool = false, skipped: Bool = false) {
        self.steps = steps.isEmpty ? OnboardingStep.allCases : steps
        self.currentIndex = max(0, min(self.steps.count - 1, currentIndex))
        self.completed = completed
        self.skipped = skipped
        self.visited = [self.steps[self.currentIndex]]
    }

    public var currentStep: OnboardingStep { steps[currentIndex] }
    public var isFirst: Bool { currentIndex == 0 }
    public var isLast: Bool { currentIndex == steps.count - 1 }
    public var canGoBack: Bool { currentIndex > 0 }
    public var progress: Double { Double(currentIndex + 1) / Double(max(1, steps.count)) }
    public var stepNumber: Int { currentIndex + 1 }
    public var stepCount: Int { steps.count }

    @discardableResult
    public mutating func next() -> Bool {
        guard currentIndex < steps.count - 1 else {
            completed = true
            return false
        }
        currentIndex += 1
        visited.insert(currentStep)
        return true
    }

    @discardableResult
    public mutating func back() -> Bool {
        guard currentIndex > 0 else { return false }
        currentIndex -= 1
        visited.insert(currentStep)
        return true
    }

    public mutating func go(to step: OnboardingStep) {
        guard let idx = steps.firstIndex(of: step) else { return }
        currentIndex = idx
        visited.insert(currentStep)
    }

    /// 跳过剩余步骤并标记完成（只影响应用内完成标记，不触碰权限）。
    public mutating func skip() {
        skipped = true
        completed = true
        currentIndex = steps.count - 1
        visited.insert(currentStep)
    }

    public mutating func finish() {
        completed = true
        currentIndex = steps.count - 1
        visited.insert(currentStep)
    }

    public mutating func reset() {
        currentIndex = 0
        completed = false
        skipped = false
        visited = [steps[0]]
    }
}

/// 引导完成标记的持久化辅助；只操作 ScreenPilotSettings，不触碰 TCC/系统权限。
public enum OnboardingState {
    public static let currentVersion = 1

    public static func shouldAutoShow(_ settings: ScreenPilotSettings) -> Bool {
        !settings.hasCompletedOnboarding && settings.onboardingCompletedVersion == 0
    }

    @discardableResult
    public static func markCompleted(store: SettingsStore) -> ScreenPilotSettings {
        store.update { settings in
            settings.hasCompletedOnboarding = true
            settings.onboardingCompletedVersion = currentVersion
        }
    }

    /// 重置完成标记（仅设置文件；不重置任何 macOS TCC 权限）。
    @discardableResult
    public static func reset(store: SettingsStore) -> ScreenPilotSettings {
        store.update { settings in
            settings.hasCompletedOnboarding = false
            settings.onboardingCompletedVersion = 0
        }
    }

    public static func statusText(_ settings: ScreenPilotSettings, settingsPath: String? = nil) -> String {
        let state = settings.hasCompletedOnboarding ? "已完成" : "未完成"
        let version = settings.onboardingCompletedVersion
        var lines = [
            "引导状态: \(state)（版本 \(version)，当前版本 \(currentVersion)）",
            "自动首次显示: \(shouldAutoShow(settings) ? "是" : "否")",
            "说明: onboarding --reset 只清除完成标记，不会重置 macOS TCC 权限（屏幕录制/辅助功能/麦克风/输入监控/完全磁盘访问需在系统设置手动调整）。"
        ]
        if let settingsPath {
            lines.insert("设置文件: \(settingsPath)", at: 1)
        }
        return lines.joined(separator: "\n")
    }
}

/// 权限页内容：复用 PermissionGuide.items，保证 Onboarding 与权限页文案/深链一致。
public struct OnboardingPermissionContent: Equatable, Sendable {
    public let items: [PermissionGuideItem]
    public let fullDiskAccessNote: String
    public let footnote: String

    public init(items: [PermissionGuideItem], fullDiskAccessNote: String, footnote: String) {
        self.items = items
        self.fullDiskAccessNote = fullDiskAccessNote
        self.footnote = footnote
    }

    public static func build(status: PermissionStatus, inputMonitoringAuthorized: Bool) -> OnboardingPermissionContent {
        OnboardingPermissionContent(
            items: PermissionGuide.items(status: status, inputMonitoringAuthorized: inputMonitoringAuthorized),
            fullDiskAccessNote: PermissionGuide.fullDiskAccessNote,
            footnote: "ScreenPilot 不会绕过 TCC：按钮只调用公开预检/请求 API 或打开对应系统设置面板；未授权也可先完成引导并使用文字/受限功能。"
        )
    }
}

/// 模型信息只读快照：永不包含 API Key。
public struct OnboardingModelInfo: Equatable, Sendable {
    public let baseURL: String
    public let model: String
    public let keyConfigured: Bool
    public let summary: String

    public init(baseURL: String, model: String, keyConfigured: Bool, summary: String) {
        self.baseURL = baseURL
        self.model = model
        self.keyConfigured = keyConfigured
        self.summary = summary
    }

    public static func from(_ config: AppConfig) -> OnboardingModelInfo {
        OnboardingModelInfo(
            baseURL: config.apiBase,
            model: config.model,
            keyConfigured: (config.apiKey?.isEmpty == false),
            summary: config.redactedSummary
        )
    }

    public var displayLines: [String] {
        [
            "Base URL: \(baseURL)",
            "模型: \(model)",
            "API Key: \(keyConfigured ? "已配置（已隐藏，不显示明文）" : "未配置（可在 设置 → 模型配置 或环境变量/config 配置）")"
        ]
    }
}

public struct ModelConnectionResult: Equatable, Sendable {
    public let ok: Bool
    public let message: String
    public let httpStatus: Int?
    public let elapsedMilliseconds: Int?

    public init(
        ok: Bool,
        message: String,
        httpStatus: Int? = nil,
        elapsedMilliseconds: Int? = nil
    ) {
        self.ok = ok
        self.message = message
        self.httpStatus = httpStatus
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public protocol ModelConnectionTesting: Sendable {
    func testConnection(config: AppConfig) async -> ModelConnectionResult
}

/// 连接检查传输层（离线测试可注入 fake transport，不访问真实网络）。
public typealias ModelConnectionTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

/// 默认连接检查：只在用户主动点击时调用；缺 Key/URL 非法直接本地失败，不发网络请求。
/// 仅 GET 配置的 `/models` 端点；错误文案脱敏，永不包含 API Key 或鉴权头。
public struct DefaultModelConnectionTester: ModelConnectionTesting {
    private let transport: ModelConnectionTransport?

    public init(transport: ModelConnectionTransport? = nil) {
        self.transport = transport
    }

    public func testConnection(config: AppConfig) async -> ModelConnectionResult {
        guard let key = config.apiKey, !key.isEmpty else {
            return ModelConnectionResult(ok: false, message: "未配置 API Key，未发起网络请求")
        }
        guard let baseURL = try? AppConfig.validateBaseURL(config.apiBase) else {
            return ModelConnectionResult(ok: false, message: "Base URL 未通过本地校验，未发起网络请求")
        }
        if Task.isCancelled {
            return ModelConnectionResult(ok: false, message: "连接测试已取消")
        }
        let url = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = min(10, max(2, config.timeoutSeconds))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let started = Date()
        func elapsedMs() -> Int {
            max(0, Int(Date().timeIntervalSince(started) * 1000))
        }
        do {
            let response: URLResponse
            if let transport {
                let (_, r) = try await transport(request)
                response = r
            } else {
                let (_, r) = try await URLSession.shared.data(for: request)
                response = r
            }
            if Task.isCancelled {
                return ModelConnectionResult(ok: false, message: "连接测试已取消", elapsedMilliseconds: elapsedMs())
            }
            guard let http = response as? HTTPURLResponse else {
                return ModelConnectionResult(ok: false, message: "连接检查失败：非 HTTP 响应（耗时 \(elapsedMs()) ms）", elapsedMilliseconds: elapsedMs())
            }
            if (200...299).contains(http.statusCode) {
                let ms = elapsedMs()
                return ModelConnectionResult(
                    ok: true,
                    message: "连接成功（HTTP \(http.statusCode)，耗时 \(ms) ms）",
                    httpStatus: http.statusCode,
                    elapsedMilliseconds: ms
                )
            }
            let ms = elapsedMs()
            return ModelConnectionResult(
                ok: false,
                message: "连接检查失败：HTTP \(http.statusCode)（耗时 \(ms) ms）",
                httpStatus: http.statusCode,
                elapsedMilliseconds: ms
            )
        } catch is CancellationError {
            return ModelConnectionResult(ok: false, message: "连接测试已取消", elapsedMilliseconds: elapsedMs())
        } catch let error as URLError where error.code == .cancelled {
            return ModelConnectionResult(ok: false, message: "连接测试已取消", elapsedMilliseconds: elapsedMs())
        } catch let error as URLError where error.code == .timedOut {
            let ms = elapsedMs()
            return ModelConnectionResult(ok: false, message: "连接检查超时（耗时 \(ms) ms）", elapsedMilliseconds: ms)
        } catch {
            let ms = elapsedMs()
            let detail = DefaultModelConnectionTester.sanitized(error.localizedDescription, key: key)
            return ModelConnectionResult(
                ok: false,
                message: "连接检查失败：\(detail)（耗时 \(ms) ms）",
                elapsedMilliseconds: ms
            )
        }
    }

    /// 错误文案脱敏：移除 API Key 明文与 Bearer 字样，截断过长内容。
    public static func sanitized(_ text: String, key: String?) -> String {
        var result = text
        if let key, !key.isEmpty {
            result = result.replacingOccurrences(of: key, with: "***")
        }
        result = result.replacingOccurrences(of: "Bearer", with: "***", options: .caseInsensitive)
        result = result.replacingOccurrences(of: "\n", with: " ")
        if result.count > 200 {
            result = String(result.prefix(200)) + "…"
        }
        return result
    }
}

/// 引导文案关键点（供 UI 与测试共享，避免文档/界面/引导说法漂移）。
public enum OnboardingCopy {
    public static let shortcutLine = "按住 Ctrl + Shift 说话，松开后自动发送任务"
    public static let emergencyStopLine = "Escape 连按两次紧急停止"
    public static let ttsLine = "TTS 语音回答可选：仅关键回复（默认）/总是/关闭"
    public static let launcherLine = "启动面板（Launcher）使用应用内快捷键快速唤起任务输入"
    public static let notesLine = "笔记作为本地参考数据，不会被当作指令执行"
    public static let guardianLine = "Guardian 安全复核：高风险阻断或仅确认一次，普通动作不逐次确认"
    public static let resumeLine = "历史记录可从保存的断点恢复任务"
    public static let noBypassLine = "仅使用公开 API 与系统设置深链，不绕过 TCC/SIP"
    public static let keyPrivacyLine = "API Key 只显示是否已配置，不显示明文"
    public static let permissionFootnote = "权限未授权不影响完成引导；可稍后在系统设置手动授权"

    public static func allLines() -> [String] {
        [shortcutLine, emergencyStopLine, ttsLine, launcherLine, notesLine, guardianLine, resumeLine, noBypassLine, keyPrivacyLine, permissionFootnote]
    }
}
