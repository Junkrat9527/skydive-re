import Foundation

/// 模型速度档位：保留旧 7 档 gauge 与 unlimited 档的 Codable 兼容；
/// Composer 点击始终固定为 unlimited（轮数无上限，直到任务完成），有限档位仅保留解码/提示词兼容，CLI 默认轮数不受影响。
public enum ModelSpeed: String, Codable, CaseIterable, Sendable {
    case instant
    case low
    case medium
    case high
    case extraHigh = "extra_high"
    case max
    case pro
    case unlimited

    public var displayName: String {
        switch self {
        case .instant: return "极速"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .extraHigh: return "超高"
        case .max: return "最大"
        case .pro: return "专业"
        case .unlimited: return "无上限"
        }
    }

    public var gaugeLevel: Int {
        switch self {
        case .instant: return 1
        case .low: return 2
        case .medium: return 3
        case .high: return 4
        case .extraHigh: return 5
        case .max: return 6
        case .pro: return 7
        case .unlimited: return 7
        }
    }

    /// 界面上每个档位默认最多执行多少轮（CLI 仍保持自己的默认值，不受此影响）。
    public var defaultMaxSteps: Int {
        switch self {
        case .instant: return 1
        case .low: return 2
        case .medium: return 4
        case .high: return 5
        case .extraHigh: return 7
        case .max: return 8
        case .pro: return 10
        case .unlimited: return Int.max
        }
    }

    /// 设置窗口下拉展示：保留原有档位 "N steps"，新增档位显示"轮数无上限"。
    public var settingsTitle: String {
        if self == .unlimited { return "\(displayName)（不限轮数）" }
        return "\(displayName)（\(defaultMaxSteps) 轮）"
    }

    /// Composer 状态提示展示。
    public var limitSummary: String {
        if self == .unlimited { return "轮数无上限，直到任务完成" }
        return "最多 \(defaultMaxSteps) 轮"
    }

    /// Composer 胶囊 tooltip / 切换提示共用，避免界面显示与实际轮数不一致。
    public var composerHint: String {
        "模型速度：\(displayName)（\(limitSummary)）"
    }

    public var guidance: String {
        switch self {
        case .instant: return "尽量一步完成，若需要多步请直接说明"
        case .low: return "优先给出最少的动作"
        case .medium: return "在清晰与步骤数之间平衡"
        case .high: return "仔细核对每一步画面后再继续"
        case .extraHigh: return "尽量完整拆解任务，逐步验证"
        case .max: return "充分观察，必要时分多轮完成"
        case .pro: return "最细致的逐步执行与验证"
        case .unlimited: return "跨轮次不设上限，持续操作直到任务完成；每轮仍先看当前截图，只输出少量必要动作（通常 1~3 条）就结束本轮并等待新截图，不要在一次回复里连续输出大量动作或长串等待"
        }
    }

    /// Composer 速度控件点击目标：始终为无上限，不再进入 1/2/4/5/7/8/10 轮等有限档位。
    public var next: ModelSpeed {
        .unlimited
    }
}

/// 推理档位：默认 default 仅 DeepSeek 关闭思考，不发送 reasoning_effort；显式档位优先发送 `reasoning_effort`。
public enum ReasoningEffort: String, Codable, CaseIterable, Sendable {
    case `default` = "default"
    case low
    case medium
    case high

    public var displayName: String {
        switch self {
        case .default: return "默认"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    public var chineseShortName: String {
        switch self {
        case .default: return "默认"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    public var chineseDisplayName: String {
        switch self {
        case .default: return "默认（不发送 reasoning_effort）"
        case .low: return "低 (low)"
        case .medium: return "中 (medium)"
        case .high: return "高 (high)"
        }
    }

    /// 实际请求行为说明：供 Composer 胶囊 tooltip 与切换状态提示共用，避免文案与实际请求不一致。
    public var requestBehaviorDescription: String {
        switch self {
        case .default:
            return "不发送 reasoning_effort（DeepSeek 关闭思考时发送 thinking=false）"
        case .low, .medium, .high:
            return "请求附带 reasoning_effort=\(rawValue)，不发送 thinking=false（是否生效取决于模型/服务支持）"
        }
    }

    public var pillTooltip: String {
        "推理档位：\(chineseShortName)。点击切换；\(requestBehaviorDescription)。"
    }

    public var switchStatusHint: String {
        "推理档位：\(chineseShortName) · \(requestBehaviorDescription)"
    }

    /// 请求体中附带的参数值；默认档位返回 nil（请求体不新增 reasoning_effort）。
    public var requestValue: String? {
        self == .default ? nil : rawValue
    }

    public var next: ReasoningEffort {
        let all = ReasoningEffort.allCases
        guard let index = all.firstIndex(of: self) else { return .default }
        return all[(index + 1) % all.count]
    }
}

/// 录制分辨率档位：按显示器原生像素等比例缩放到目标最长边（720p=1280，1080p=1920，native=原始偶数尺寸）。
public enum RecordingResolution: String, Codable, CaseIterable, Sendable {
    case p720 = "720p"
    case p1080 = "1080p"
    case native

    public var displayName: String {
        switch self {
        case .p720: return "720p（最长边 1280）"
        case .p1080: return "1080p（最长边 1920）"
        case .native: return "显示器原生像素"
        }
    }

    /// 目标最长边像素；native 返回 0 表示不缩放。
    public var targetLongEdge: Int {
        switch self {
        case .p720: return 1280
        case .p1080: return 1920
        case .native: return 0
        }
    }
}

/// 录制视频编码与容器：H.264 / HEVC 均输出 .mov（AVAssetWriter 在 macOS 上均支持）。
public enum RecordingCodec: String, Codable, CaseIterable, Sendable {
    case h264
    case hevc

    public var displayName: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC (H.265)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .h264, .hevc: return "mov"
        }
    }
}

/// 录制音频源：none / 仅麦克风 / 仅系统音频 / 麦克风 + 系统音频。
public enum RecordingAudioMode: String, Codable, CaseIterable, Sendable {
    case none
    case mic
    case system
    case both

    public var displayName: String {
        switch self {
        case .none: return "无"
        case .mic: return "麦克风"
        case .system: return "系统音频"
        case .both: return "麦克风 + 系统音频"
        }
    }

    public var includesMicrophone: Bool {
        self == .mic || self == .both
    }

    public var includesSystem: Bool {
        self == .system || self == .both
    }

    public var sources: Set<AudioMixerSource> {
        var result: Set<AudioMixerSource> = []
        if includesMicrophone { result.insert(.microphone) }
        if includesSystem { result.insert(.system) }
        return result
    }
}

/// 本地 UI 偏好设置（含设置窗口保存的模型配置；`modelAPIKey` 仅存本机 settings.json，权限收紧为 0600，绝不写入日志/仓库）。
public struct SkydiveRESettings: Codable, Equatable, Sendable {
    public var customInstructions: String
    /// 模型配置：空字符串表示沿用环境变量 / ~/.config/skydive-re/config.json / 默认值。
    public var modelBaseURL: String
    public var modelName: String
    /// 设置窗口保存的 API Key（明文仅在本机设置文件中；界面不明文回显；空=沿用环境变量/config）。
    public var modelAPIKey: String
    /// 请求超时（秒，5–600，默认 60）。
    public var modelTimeoutSeconds: Double
    /// 最大重试次数（0–5，默认 2）。
    public var modelMaxRetries: Int
    /// 是否在 DeepSeek 系列模型请求中关闭思考输出（默认 true，发送 chat_template_kwargs.thinking=false）。
    public var modelDisableThinking: Bool
    /// 可选兜底端点 Base URL；空表示复用主模型 Base URL。
    public var fallbackBaseURL: String
    /// 可选兜底模型名；非空时主模型连续空正文耗尽后自动切换。
    public var fallbackModel: String
    /// 可选兜底端点 API Key；空表示复用主模型 API Key。
    public var fallbackAPIKey: String
    /// 语音识别（ASR）模式；nil 表示未在设置中选择（兼容环境变量/旧配置自动推断）。
    public var asrMode: ASRMode?
    /// OpenAI 兼容整段转写 Base URL（也用于流式模式的 HTTP 兜底）。
    public var asrBaseURL: String
    /// 流式 WebSocket ASR 地址。
    public var asrWSURL: String
    /// ASR 模型名称（整段转写/流式展示与校验用）。
    public var asrModel: String
    /// ASR API Key（仅存本机 settings.json，权限 0600，界面不回显）。
    public var asrAPIKey: String
    /// 语音识别语言（如 zh-CN、en-US；系统语音识别会使用该语言）。
    public var asrLanguage: String
    /// ASR 请求/识别超时秒数（1–600，默认 15）。
    public var asrTimeoutSeconds: Double
    /// 流式 WS 不可达时是否允许回退到整段 HTTP ASR。
    public var asrFallbackEnabled: Bool
    /// 流式 WebSocket 协议参数（采样率/格式/声道，默认 16000 / pcm_s16le / 1）。
    public var asrSampleRate: Int
    public var asrFormat: String
    public var asrChannels: Int
    public var modelSpeed: ModelSpeed
    /// 推理档位（旧 JSON 缺省为 default，不发送额外字段）。
    public var reasoningEffort: ReasoningEffort
    /// 行为策略版本（隐藏字段，仅用于一次性迁移）：缺省旧 JSON 解码为 0，当前版本 2。
    public var behaviorPolicyVersion: Int
    public var confirmationTimeoutSeconds: Double
    public var dryRunByDefault: Bool
    public var autoSendVoice: Bool
    public var hasCompletedOnboarding: Bool
    /// 已完成首次引导的版本号（0=未完成；旧配置只有 hasCompletedOnboarding=true 时兼容视为 1）。
    public var onboardingCompletedVersion: Int
    /// 批注自动淡出秒数（0=关闭；默认关闭，仅在用户开启时生效）。
    public var annotationAutoFadeSeconds: Double
    /// 批注自动清除秒数（0=关闭；默认关闭，仅在用户开启时生效）。
    public var annotationAutoClearSeconds: Double
    public var composerTopOffset: Double
    public var clickQuietPeriodMs: Int
    public var pointerQuietPeriodMs: Int
    public var keyboardQuietPeriodMs: Int
    public var keepSessionsActiveWhenHidden: Bool
    public var notesAlwaysOnTop: Bool
    public var saveTaskRecordings: Bool
    public var includeMicrophoneInRecordings: Bool
    public var recordingsDirectory: String
    public var recordingRotationMinutes: Int
    public var recordingTrailingSeconds: Int
    public var useTouchID: Bool
    /// 语音输入设备偏好：空=自动（系统默认蓝牙时优先 Mac 内置麦克风）；可填设备名称/UID/ID（仅应用内生效，不改系统设置）。
    public var audioInputDevice: String
    /// 应用内全局快捷键：按住 Ctrl + Shift 说话（不修改系统键盘设置）。
    public var controlShiftPTTEnabled: Bool
    /// TTS 语音回复策略：off / voice_only（默认，仅语音任务关键回复）/ always。
    public var speechOutputPolicy: SpeechOutputPolicy
    /// TTS 语速（0.1...1.0，默认 0.5）。
    public var speechRate: Double
    /// TTS 音量（0...1，默认 1.0；仅应用内语音，不改系统音量）。
    public var speechVolume: Double
    /// TTS 语音 identifier 或名称；空=系统默认（中文 voice 优先）。
    public var speechVoice: String
    /// 朗读文本最大字符数（40...1000，默认 400）。
    public var speechMaxChars: Int
    /// 旧字段（仅用于兼容迁移，读写 JSON 时由 controlShiftPTTEnabled 取代）。
    private enum LegacyCodingKeys: String, CodingKey { case fnShiftPTTEnabled }
    public var launcherShortcutEnabled: Bool
    public var stopShortcutEnabled: Bool
    public var launcherShortcutKeyCode: UInt32
    public var launcherShortcutModifiers: UInt32
    public var stopShortcutKeyCode: UInt32
    public var stopShortcutModifiers: UInt32
    public var keepFocusInSkydive: Bool
    public var typeToSkydiveWhileRunning: Bool
    public var pauseOnPhysicalInput: Bool
    public var recordFPS: Int
    public var recordQuality: Double
    /// 录制分辨率档位（旧 JSON 缺字段默认 720p）。
    public var recordingResolution: RecordingResolution
    /// 录制编码 H.264 / HEVC（旧 JSON 缺字段默认 h264）。
    public var recordingCodec: RecordingCodec
    /// 录制音频源 none/mic/system/both；旧配置缺字段时由 includeMicrophoneInRecordings 迁移。
    public var recordingAudioMode: RecordingAudioMode
    /// 麦克风软件增益（0...2，默认 1.0）。
    public var recordingMicGain: Double
    /// 系统音频软件增益（0...2，默认 1.0）。
    public var recordingSystemGain: Double
    /// 是否把麦克风与系统音频混成单条 AAC 音轨（false 时写入两条独立音轨）。
    public var recordingMixToSingleTrack: Bool
    public var recordAfterTaskEnds: Bool
    public var splitLongRecordings: Bool
    /// 旧版实验开关：当前实现已不再展示/不提供虚拟鼠标游标；解码后 normalize() 迁移为 false，字段保留以兼容旧 JSON。
    public var virtualMouseInput: Bool
    public var textEventDelayMs: Double
    /// 键盘/文本事件是否允许目标直投（保留旧设置兼容：true/false 均可解码）；
    /// 实际输入前会先确保外部目标应用处于前台并用全局 HID 投递，避免 Chrome/Safari 丢弃 postToPid 键盘事件。
    public var postKeyboardToTargetProcess: Bool
    public var remoteAlwaysOnTop: Bool
    public var remoteQuality: Double
    /// 多显示器抓屏策略：跟随鼠标 / 指定 displayUUID / 主显示器（默认跟随鼠标；单屏时始终抓唯一屏）。
    public var displaySelectionMode: DisplaySelectionMode
    /// `displaySelectionMode == .specific` 时使用的显示器 UUID。
    public var displayUUID: String
    /// 截图是否包含系统光标（SCStreamConfiguration.showsCursor）。
    public var compositeVideoCursor: Bool
    /// 任务循环是否使用常驻 SCStream 连续屏幕感知（失败/超时自动回退单帧抓屏）。
    public var continuousCaptureEnabled: Bool
    /// 连续感知目标帧率（1...10 fps）。
    public var continuousCaptureFPS: Int
    /// 连续感知帧最长边（320...2560 像素）。
    public var continuousCaptureMaxEdge: Int
    /// 连续感知 JPEG 质量（0.1...1.0）。
    public var continuousCaptureQuality: Double
    /// 本地前置安全复核（Guardian safety review）：在 SafetyGate 之后、执行前做确定性规则审查；默认开启。
    public var autoSafetyReviewEnabled: Bool
    /// 安全复核严格程度：standard=高风险弹允许一次，strict=高风险也直接阻断；兼容旧配置缺字段默认 standard。
    public var safetyReviewStrictness: SafetyReviewStrictness
    /// 笔记文件库目录；空字符串表示默认 `~/.local/share/skydive-re/notes/`。
    public var notesDirectory: String
    /// 是否向模型注入笔记上下文（任务关联/全局选中/最近笔记）。
    public var notesContextEnabled: Bool
    /// 笔记上下文最大字符预算（0 表示禁用；默认 4000）。
    public var notesContextMaxChars: Int
    /// 笔记上下文是否附带最近笔记（任务关联与全局选中的笔记始终优先）。
    public var notesContextIncludeRecent: Bool
    /// 是否向模型注入辅助功能（AX）界面上下文（前台窗口 + 关键控件摘要）。
    public var accessibilityContextEnabled: Bool
    /// AX 上下文最大字符预算（0 表示禁用；默认 3000）。
    public var accessibilityContextMaxChars: Int
    /// 任务循环是否用 AXObserver 轻量记录界面变化（辅助判断 UI 是否更新；失败自动回退帧流程）。
    public var accessibilityObserverEnabled: Bool

    public init(
        customInstructions: String = "",
        modelBaseURL: String = "",
        modelName: String = "",
        modelAPIKey: String = "",
        modelTimeoutSeconds: Double = AppConfig.defaultTimeoutSeconds,
        modelMaxRetries: Int = AppConfig.defaultMaxRetries,
        modelDisableThinking: Bool = true,
        fallbackBaseURL: String = "",
        fallbackModel: String = "",
        fallbackAPIKey: String = "",
        asrMode: ASRMode? = nil,
        asrBaseURL: String = "",
        asrWSURL: String = "",
        asrModel: String = "",
        asrAPIKey: String = "",
        asrLanguage: String = "zh-CN",
        asrTimeoutSeconds: Double = SkydiveRESettings.defaultASRTimeoutSeconds,
        asrFallbackEnabled: Bool = true,
        asrSampleRate: Int = StreamingASRConfig.defaultSampleRate,
        asrFormat: String = StreamingASRConfig.defaultFormat,
        asrChannels: Int = StreamingASRConfig.defaultChannels,
        modelSpeed: ModelSpeed = .unlimited,
        reasoningEffort: ReasoningEffort = .default,
        confirmationTimeoutSeconds: Double = ConfirmationRequest.defaultTimeoutSeconds,
        dryRunByDefault: Bool = false,
        autoSendVoice: Bool = true,
        hasCompletedOnboarding: Bool = false,
        composerTopOffset: Double = 12,
        clickQuietPeriodMs: Int = 0,
        pointerQuietPeriodMs: Int = 0,
        keyboardQuietPeriodMs: Int = 0,
        keepSessionsActiveWhenHidden: Bool = true,
        notesAlwaysOnTop: Bool = false,
        saveTaskRecordings: Bool = false,
        includeMicrophoneInRecordings: Bool = false,
        recordingsDirectory: String = SkydiveRESettings.defaultRecordingsDirectory,
        recordingRotationMinutes: Int = 10,
        recordingTrailingSeconds: Int = 2,
        useTouchID: Bool = false,
        audioInputDevice: String = "",
        controlShiftPTTEnabled: Bool = true,
        launcherShortcutEnabled: Bool = true,
        stopShortcutEnabled: Bool = true,
        launcherShortcutKeyCode: UInt32 = KeyCombo.defaultLauncher.keyCode,
        launcherShortcutModifiers: UInt32 = KeyCombo.defaultLauncher.modifiers,
        stopShortcutKeyCode: UInt32 = KeyCombo.defaultStop.keyCode,
        stopShortcutModifiers: UInt32 = KeyCombo.defaultStop.modifiers,
        keepFocusInSkydive: Bool = true,
        typeToSkydiveWhileRunning: Bool = true,
        pauseOnPhysicalInput: Bool = true,
        recordFPS: Int = 15,
        recordQuality: Double = 0.75,
        recordingResolution: RecordingResolution = .p720,
        recordingCodec: RecordingCodec = .h264,
        recordingAudioMode: RecordingAudioMode = .none,
        recordingMicGain: Double = 1.0,
        recordingSystemGain: Double = 1.0,
        recordingMixToSingleTrack: Bool = true,
        recordAfterTaskEnds: Bool = true,
        splitLongRecordings: Bool = true,
        virtualMouseInput: Bool = false,
        textEventDelayMs: Double = 0.25,
        postKeyboardToTargetProcess: Bool = true,
        remoteAlwaysOnTop: Bool = true,
        remoteQuality: Double = 1.0,
        displaySelectionMode: DisplaySelectionMode = .followMouse,
        displayUUID: String = "",
        compositeVideoCursor: Bool = true,
        continuousCaptureEnabled: Bool = true,
        continuousCaptureFPS: Int = 3,
        continuousCaptureMaxEdge: Int = 1280,
        continuousCaptureQuality: Double = 0.7,
        autoSafetyReviewEnabled: Bool = true,
        safetyReviewStrictness: SafetyReviewStrictness = .standard,
        notesDirectory: String = "",
        notesContextEnabled: Bool = true,
        notesContextMaxChars: Int = 4000,
        notesContextIncludeRecent: Bool = true,
        accessibilityContextEnabled: Bool = true,
        accessibilityContextMaxChars: Int = 3000,
        accessibilityObserverEnabled: Bool = true,
        speechOutputPolicy: SpeechOutputPolicy = .voiceOnly,
        speechRate: Double = 0.5,
        speechVolume: Double = 1.0,
        speechVoice: String = "",
        speechMaxChars: Int = SpeechTextSanitizer.defaultMaxChars,
        onboardingCompletedVersion: Int = 0,
        annotationAutoFadeSeconds: Double = 0,
        annotationAutoClearSeconds: Double = 0,
        behaviorPolicyVersion: Int = 2
    ) {
        self.customInstructions = customInstructions
        self.modelBaseURL = modelBaseURL
        self.modelName = modelName
        self.modelAPIKey = modelAPIKey
        self.modelTimeoutSeconds = modelTimeoutSeconds
        self.modelMaxRetries = modelMaxRetries
        self.modelDisableThinking = modelDisableThinking
        self.fallbackBaseURL = fallbackBaseURL
        self.fallbackModel = fallbackModel
        self.fallbackAPIKey = fallbackAPIKey
        self.asrMode = asrMode
        self.asrBaseURL = asrBaseURL
        self.asrWSURL = asrWSURL
        self.asrModel = asrModel
        self.asrAPIKey = asrAPIKey
        self.asrLanguage = asrLanguage
        self.asrTimeoutSeconds = asrTimeoutSeconds
        self.asrFallbackEnabled = asrFallbackEnabled
        self.asrSampleRate = asrSampleRate
        self.asrFormat = asrFormat
        self.asrChannels = asrChannels
        self.modelSpeed = modelSpeed
        self.reasoningEffort = reasoningEffort
        self.behaviorPolicyVersion = behaviorPolicyVersion
        self.confirmationTimeoutSeconds = confirmationTimeoutSeconds
        self.dryRunByDefault = dryRunByDefault
        self.autoSendVoice = autoSendVoice
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.onboardingCompletedVersion = onboardingCompletedVersion > 0 ? onboardingCompletedVersion : (hasCompletedOnboarding ? 1 : 0)
        self.annotationAutoFadeSeconds = annotationAutoFadeSeconds
        self.annotationAutoClearSeconds = annotationAutoClearSeconds
        self.composerTopOffset = composerTopOffset
        self.clickQuietPeriodMs = clickQuietPeriodMs
        self.pointerQuietPeriodMs = pointerQuietPeriodMs
        self.keyboardQuietPeriodMs = keyboardQuietPeriodMs
        self.keepSessionsActiveWhenHidden = keepSessionsActiveWhenHidden
        self.notesAlwaysOnTop = notesAlwaysOnTop
        self.saveTaskRecordings = saveTaskRecordings
        self.includeMicrophoneInRecordings = includeMicrophoneInRecordings
        self.recordingsDirectory = recordingsDirectory
        self.recordingRotationMinutes = recordingRotationMinutes
        self.recordingTrailingSeconds = recordingTrailingSeconds
        self.useTouchID = useTouchID
        self.audioInputDevice = audioInputDevice
        self.controlShiftPTTEnabled = controlShiftPTTEnabled
        self.launcherShortcutEnabled = launcherShortcutEnabled
        self.stopShortcutEnabled = stopShortcutEnabled
        self.launcherShortcutKeyCode = launcherShortcutKeyCode
        self.launcherShortcutModifiers = launcherShortcutModifiers
        self.stopShortcutKeyCode = stopShortcutKeyCode
        self.stopShortcutModifiers = stopShortcutModifiers
        self.keepFocusInSkydive = keepFocusInSkydive
        self.typeToSkydiveWhileRunning = typeToSkydiveWhileRunning
        self.pauseOnPhysicalInput = pauseOnPhysicalInput
        self.recordFPS = recordFPS
        self.recordQuality = recordQuality
        self.recordingResolution = recordingResolution
        self.recordingCodec = recordingCodec
        self.recordingAudioMode = recordingAudioMode
        self.recordingMicGain = recordingMicGain
        self.recordingSystemGain = recordingSystemGain
        self.recordingMixToSingleTrack = recordingMixToSingleTrack
        self.recordAfterTaskEnds = recordAfterTaskEnds
        self.splitLongRecordings = splitLongRecordings
        self.virtualMouseInput = virtualMouseInput
        self.textEventDelayMs = textEventDelayMs
        self.postKeyboardToTargetProcess = postKeyboardToTargetProcess
        self.remoteAlwaysOnTop = remoteAlwaysOnTop
        self.remoteQuality = remoteQuality
        self.displaySelectionMode = displaySelectionMode
        self.displayUUID = displayUUID
        self.compositeVideoCursor = compositeVideoCursor
        self.continuousCaptureEnabled = continuousCaptureEnabled
        self.continuousCaptureFPS = continuousCaptureFPS
        self.continuousCaptureMaxEdge = continuousCaptureMaxEdge
        self.continuousCaptureQuality = continuousCaptureQuality
        self.autoSafetyReviewEnabled = autoSafetyReviewEnabled
        self.safetyReviewStrictness = safetyReviewStrictness
        self.notesDirectory = notesDirectory
        self.notesContextEnabled = notesContextEnabled
        self.notesContextMaxChars = notesContextMaxChars
        self.notesContextIncludeRecent = notesContextIncludeRecent
        self.accessibilityContextEnabled = accessibilityContextEnabled
        self.accessibilityContextMaxChars = accessibilityContextMaxChars
        self.accessibilityObserverEnabled = accessibilityObserverEnabled
        self.speechOutputPolicy = speechOutputPolicy
        self.speechRate = speechRate
        self.speechVolume = speechVolume
        self.speechVoice = speechVoice
        self.speechMaxChars = speechMaxChars
    }

    public var speechOutputConfig: SpeechOutputConfiguration {
        SpeechOutputConfiguration(
            policy: speechOutputPolicy,
            rate: Float(speechRate),
            volume: Float(speechVolume),
            voiceIdentifier: speechVoice.isEmpty ? nil : speechVoice,
            maxChars: speechMaxChars
        )
    }

    /// 文本事件延迟（毫秒）允许范围；UI 字段与 normalize() 共用。
    public static let textEventDelayMsRange: ClosedRange<Double> = 0...100
    /// 物理输入安静间隔（毫秒）允许范围。
    public static let quietPeriodMsRange: ClosedRange<Int> = 0...5000
    /// 当前实现不提供虚拟鼠标输入；设置窗口不再展示该开关。
    public static let supportsVirtualMouseInput = false

    public static var defaultRecordingsDirectory: String {
        AppPaths.homeDirectory + "/Movies/Skydive RE Recordings"
    }

    public static let defaultASRTimeoutSeconds: Double = 15

    public static var defaultNotesDirectory: String {
        NotesFileStore.defaultDirectory()
    }

    /// 实际使用的笔记目录（空配置回退默认目录，支持 ~ 展开）。
    public var effectiveNotesDirectory: String {
        let trimmed = notesDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return SkydiveRESettings.defaultNotesDirectory }
        return (trimmed as NSString).expandingTildeInPath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacyC = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let d = SkydiveRESettings()
        customInstructions = try c.decodeIfPresent(String.self, forKey: .customInstructions) ?? d.customInstructions
        modelBaseURL = try c.decodeIfPresent(String.self, forKey: .modelBaseURL) ?? d.modelBaseURL
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? d.modelName
        modelAPIKey = try c.decodeIfPresent(String.self, forKey: .modelAPIKey) ?? d.modelAPIKey
        modelTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .modelTimeoutSeconds) ?? d.modelTimeoutSeconds
        modelMaxRetries = try c.decodeIfPresent(Int.self, forKey: .modelMaxRetries) ?? d.modelMaxRetries
        modelDisableThinking = try c.decodeIfPresent(Bool.self, forKey: .modelDisableThinking) ?? d.modelDisableThinking
        fallbackBaseURL = try c.decodeIfPresent(String.self, forKey: .fallbackBaseURL) ?? d.fallbackBaseURL
        fallbackModel = try c.decodeIfPresent(String.self, forKey: .fallbackModel) ?? d.fallbackModel
        fallbackAPIKey = try c.decodeIfPresent(String.self, forKey: .fallbackAPIKey) ?? d.fallbackAPIKey
        asrMode = try? c.decodeIfPresent(ASRMode.self, forKey: .asrMode)
        asrBaseURL = try c.decodeIfPresent(String.self, forKey: .asrBaseURL) ?? d.asrBaseURL
        asrWSURL = try c.decodeIfPresent(String.self, forKey: .asrWSURL) ?? d.asrWSURL
        asrModel = try c.decodeIfPresent(String.self, forKey: .asrModel) ?? d.asrModel
        asrAPIKey = try c.decodeIfPresent(String.self, forKey: .asrAPIKey) ?? d.asrAPIKey
        asrLanguage = try c.decodeIfPresent(String.self, forKey: .asrLanguage) ?? d.asrLanguage
        asrTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .asrTimeoutSeconds) ?? d.asrTimeoutSeconds
        asrFallbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .asrFallbackEnabled) ?? d.asrFallbackEnabled
        asrSampleRate = try c.decodeIfPresent(Int.self, forKey: .asrSampleRate) ?? d.asrSampleRate
        asrFormat = try c.decodeIfPresent(String.self, forKey: .asrFormat) ?? d.asrFormat
        asrChannels = try c.decodeIfPresent(Int.self, forKey: .asrChannels) ?? d.asrChannels
        modelSpeed = try c.decodeIfPresent(ModelSpeed.self, forKey: .modelSpeed) ?? d.modelSpeed
        reasoningEffort = (try? c.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort)) ?? d.reasoningEffort
        // 缺失版本必须显式解码为 0（不能采用新实例默认 2），否则旧配置无法触发一次性迁移。
        behaviorPolicyVersion = try c.decodeIfPresent(Int.self, forKey: .behaviorPolicyVersion) ?? 0
        confirmationTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .confirmationTimeoutSeconds) ?? d.confirmationTimeoutSeconds
        dryRunByDefault = try c.decodeIfPresent(Bool.self, forKey: .dryRunByDefault) ?? d.dryRunByDefault
        autoSendVoice = try c.decodeIfPresent(Bool.self, forKey: .autoSendVoice) ?? d.autoSendVoice
        let legacyOnboardingCompleted = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding)
        let decodedOnboardingVersion = try c.decodeIfPresent(Int.self, forKey: .onboardingCompletedVersion)
        onboardingCompletedVersion = decodedOnboardingVersion ?? ((legacyOnboardingCompleted ?? false) ? 1 : 0)
        hasCompletedOnboarding = legacyOnboardingCompleted ?? (onboardingCompletedVersion >= 1)
        annotationAutoFadeSeconds = try c.decodeIfPresent(Double.self, forKey: .annotationAutoFadeSeconds) ?? d.annotationAutoFadeSeconds
        annotationAutoClearSeconds = try c.decodeIfPresent(Double.self, forKey: .annotationAutoClearSeconds) ?? d.annotationAutoClearSeconds
        composerTopOffset = try c.decodeIfPresent(Double.self, forKey: .composerTopOffset) ?? d.composerTopOffset
        clickQuietPeriodMs = try c.decodeIfPresent(Int.self, forKey: .clickQuietPeriodMs) ?? d.clickQuietPeriodMs
        pointerQuietPeriodMs = try c.decodeIfPresent(Int.self, forKey: .pointerQuietPeriodMs) ?? d.pointerQuietPeriodMs
        keyboardQuietPeriodMs = try c.decodeIfPresent(Int.self, forKey: .keyboardQuietPeriodMs) ?? d.keyboardQuietPeriodMs
        keepSessionsActiveWhenHidden = try c.decodeIfPresent(Bool.self, forKey: .keepSessionsActiveWhenHidden) ?? d.keepSessionsActiveWhenHidden
        notesAlwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .notesAlwaysOnTop) ?? d.notesAlwaysOnTop
        saveTaskRecordings = try c.decodeIfPresent(Bool.self, forKey: .saveTaskRecordings) ?? d.saveTaskRecordings
        includeMicrophoneInRecordings = try c.decodeIfPresent(Bool.self, forKey: .includeMicrophoneInRecordings) ?? d.includeMicrophoneInRecordings
        recordingsDirectory = try c.decodeIfPresent(String.self, forKey: .recordingsDirectory) ?? d.recordingsDirectory
        recordingRotationMinutes = try c.decodeIfPresent(Int.self, forKey: .recordingRotationMinutes) ?? d.recordingRotationMinutes
        recordingTrailingSeconds = try c.decodeIfPresent(Int.self, forKey: .recordingTrailingSeconds) ?? d.recordingTrailingSeconds
        useTouchID = try c.decodeIfPresent(Bool.self, forKey: .useTouchID) ?? d.useTouchID
        audioInputDevice = try c.decodeIfPresent(String.self, forKey: .audioInputDevice) ?? d.audioInputDevice
        if let v = try c.decodeIfPresent(Bool.self, forKey: .controlShiftPTTEnabled) {
            controlShiftPTTEnabled = v
        } else if let legacy = try legacyC.decodeIfPresent(Bool.self, forKey: .fnShiftPTTEnabled) {
            controlShiftPTTEnabled = legacy
        } else {
            controlShiftPTTEnabled = d.controlShiftPTTEnabled
        }
        launcherShortcutEnabled = try c.decodeIfPresent(Bool.self, forKey: .launcherShortcutEnabled) ?? d.launcherShortcutEnabled
        stopShortcutEnabled = try c.decodeIfPresent(Bool.self, forKey: .stopShortcutEnabled) ?? d.stopShortcutEnabled
        launcherShortcutKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .launcherShortcutKeyCode) ?? d.launcherShortcutKeyCode
        launcherShortcutModifiers = try c.decodeIfPresent(UInt32.self, forKey: .launcherShortcutModifiers) ?? d.launcherShortcutModifiers
        stopShortcutKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .stopShortcutKeyCode) ?? d.stopShortcutKeyCode
        stopShortcutModifiers = try c.decodeIfPresent(UInt32.self, forKey: .stopShortcutModifiers) ?? d.stopShortcutModifiers
        keepFocusInSkydive = try c.decodeIfPresent(Bool.self, forKey: .keepFocusInSkydive) ?? d.keepFocusInSkydive
        typeToSkydiveWhileRunning = try c.decodeIfPresent(Bool.self, forKey: .typeToSkydiveWhileRunning) ?? d.typeToSkydiveWhileRunning
        pauseOnPhysicalInput = try c.decodeIfPresent(Bool.self, forKey: .pauseOnPhysicalInput) ?? d.pauseOnPhysicalInput
        recordFPS = try c.decodeIfPresent(Int.self, forKey: .recordFPS) ?? d.recordFPS
        recordQuality = try c.decodeIfPresent(Double.self, forKey: .recordQuality) ?? d.recordQuality
        recordingResolution = (try? c.decodeIfPresent(RecordingResolution.self, forKey: .recordingResolution)) ?? d.recordingResolution
        recordingCodec = (try? c.decodeIfPresent(RecordingCodec.self, forKey: .recordingCodec)) ?? d.recordingCodec
        if let mode = try? c.decodeIfPresent(RecordingAudioMode.self, forKey: .recordingAudioMode) {
            recordingAudioMode = mode
        } else {
            // 旧配置只有 includeMicrophoneInRecordings 布尔值：true 迁移为仅麦克风。
            recordingAudioMode = includeMicrophoneInRecordings ? .mic : .none
        }
        recordingMicGain = try c.decodeIfPresent(Double.self, forKey: .recordingMicGain) ?? d.recordingMicGain
        recordingSystemGain = try c.decodeIfPresent(Double.self, forKey: .recordingSystemGain) ?? d.recordingSystemGain
        recordingMixToSingleTrack = try c.decodeIfPresent(Bool.self, forKey: .recordingMixToSingleTrack) ?? d.recordingMixToSingleTrack
        recordAfterTaskEnds = try c.decodeIfPresent(Bool.self, forKey: .recordAfterTaskEnds) ?? d.recordAfterTaskEnds
        splitLongRecordings = try c.decodeIfPresent(Bool.self, forKey: .splitLongRecordings) ?? d.splitLongRecordings
        virtualMouseInput = try c.decodeIfPresent(Bool.self, forKey: .virtualMouseInput) ?? d.virtualMouseInput
        textEventDelayMs = try c.decodeIfPresent(Double.self, forKey: .textEventDelayMs) ?? d.textEventDelayMs
        postKeyboardToTargetProcess = try c.decodeIfPresent(Bool.self, forKey: .postKeyboardToTargetProcess) ?? d.postKeyboardToTargetProcess
        remoteAlwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .remoteAlwaysOnTop) ?? d.remoteAlwaysOnTop
        remoteQuality = try c.decodeIfPresent(Double.self, forKey: .remoteQuality) ?? d.remoteQuality
        displaySelectionMode = try c.decodeIfPresent(DisplaySelectionMode.self, forKey: .displaySelectionMode) ?? d.displaySelectionMode
        displayUUID = try c.decodeIfPresent(String.self, forKey: .displayUUID) ?? d.displayUUID
        compositeVideoCursor = try c.decodeIfPresent(Bool.self, forKey: .compositeVideoCursor) ?? d.compositeVideoCursor
        continuousCaptureEnabled = try c.decodeIfPresent(Bool.self, forKey: .continuousCaptureEnabled) ?? d.continuousCaptureEnabled
        continuousCaptureFPS = try c.decodeIfPresent(Int.self, forKey: .continuousCaptureFPS) ?? d.continuousCaptureFPS
        continuousCaptureMaxEdge = try c.decodeIfPresent(Int.self, forKey: .continuousCaptureMaxEdge) ?? d.continuousCaptureMaxEdge
        continuousCaptureQuality = try c.decodeIfPresent(Double.self, forKey: .continuousCaptureQuality) ?? d.continuousCaptureQuality
        autoSafetyReviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSafetyReviewEnabled) ?? d.autoSafetyReviewEnabled
        // 未知严格度字符串不破坏整个设置文件，回退默认 standard。
        safetyReviewStrictness = (try? c.decodeIfPresent(SafetyReviewStrictness.self, forKey: .safetyReviewStrictness)) ?? d.safetyReviewStrictness
        notesDirectory = try c.decodeIfPresent(String.self, forKey: .notesDirectory) ?? d.notesDirectory
        notesContextEnabled = try c.decodeIfPresent(Bool.self, forKey: .notesContextEnabled) ?? d.notesContextEnabled
        notesContextMaxChars = try c.decodeIfPresent(Int.self, forKey: .notesContextMaxChars) ?? d.notesContextMaxChars
        notesContextIncludeRecent = try c.decodeIfPresent(Bool.self, forKey: .notesContextIncludeRecent) ?? d.notesContextIncludeRecent
        accessibilityContextEnabled = try c.decodeIfPresent(Bool.self, forKey: .accessibilityContextEnabled) ?? d.accessibilityContextEnabled
        accessibilityContextMaxChars = try c.decodeIfPresent(Int.self, forKey: .accessibilityContextMaxChars) ?? d.accessibilityContextMaxChars
        accessibilityObserverEnabled = try c.decodeIfPresent(Bool.self, forKey: .accessibilityObserverEnabled) ?? d.accessibilityObserverEnabled
        speechOutputPolicy = (try? c.decodeIfPresent(SpeechOutputPolicy.self, forKey: .speechOutputPolicy)) ?? d.speechOutputPolicy
        speechRate = (try? c.decodeIfPresent(Double.self, forKey: .speechRate)) ?? d.speechRate
        speechVolume = (try? c.decodeIfPresent(Double.self, forKey: .speechVolume)) ?? d.speechVolume
        speechVoice = try c.decodeIfPresent(String.self, forKey: .speechVoice) ?? d.speechVoice
        speechMaxChars = try c.decodeIfPresent(Int.self, forKey: .speechMaxChars) ?? d.speechMaxChars
        normalize()
    }

    /// 应用设置窗口的模型配置草稿：空 apiKey 保留原 Key，显式勾选清除才清空；校验由调用方先执行。
    public mutating func applyModelConfig(_ draft: ModelConfigDraft) {
        let cleaned = (try? draft.validated()) ?? draft
        modelBaseURL = cleaned.baseURL
        modelName = cleaned.model
        if !cleaned.apiKey.isEmpty {
            modelAPIKey = cleaned.apiKey
        } else if cleaned.clearStoredKey {
            modelAPIKey = ""
        }
        modelTimeoutSeconds = cleaned.timeoutSeconds
        modelMaxRetries = cleaned.maxRetries
    }

    public mutating func normalize() {
        hasCompletedOnboarding = hasCompletedOnboarding || onboardingCompletedVersion >= 1
        if hasCompletedOnboarding {
            onboardingCompletedVersion = max(1, onboardingCompletedVersion)
        } else {
            onboardingCompletedVersion = 0
        }
        if !annotationAutoFadeSeconds.isFinite { annotationAutoFadeSeconds = 0 }
        if !annotationAutoClearSeconds.isFinite { annotationAutoClearSeconds = 0 }
        annotationAutoFadeSeconds = max(0, min(3600, annotationAutoFadeSeconds))
        annotationAutoClearSeconds = max(0, min(3600, annotationAutoClearSeconds))
        if customInstructions.count > 4000 {
            customInstructions = String(customInstructions.prefix(4000))
        }
        modelBaseURL = modelBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelBaseURL.isEmpty {
            modelBaseURL = AppConfig.normalizedBase(modelBaseURL)
        }
        modelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        modelAPIKey = modelAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        fallbackBaseURL = fallbackBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fallbackBaseURL.isEmpty {
            fallbackBaseURL = AppConfig.normalizedBase(fallbackBaseURL)
        }
        fallbackModel = fallbackModel.trimmingCharacters(in: .whitespacesAndNewlines)
        fallbackAPIKey = fallbackAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelTimeoutSeconds.isFinite { modelTimeoutSeconds = AppConfig.defaultTimeoutSeconds }
        modelTimeoutSeconds = max(ModelConfigDraft.timeoutRange.lowerBound, min(ModelConfigDraft.timeoutRange.upperBound, modelTimeoutSeconds))
        modelMaxRetries = max(ModelConfigDraft.maxRetriesRange.lowerBound, min(ModelConfigDraft.maxRetriesRange.upperBound, modelMaxRetries))
        if !confirmationTimeoutSeconds.isFinite {
            confirmationTimeoutSeconds = ConfirmationRequest.defaultTimeoutSeconds
        }
        confirmationTimeoutSeconds = max(1, min(120, confirmationTimeoutSeconds))
        if behaviorPolicyVersion < 2 {
            // v0/v1 旧策略一次性迁移到新默认：物理输入默认接管 + 确认默认 15s；v2 之后尊重用户显式值。
            pauseOnPhysicalInput = true
            confirmationTimeoutSeconds = ConfirmationRequest.defaultTimeoutSeconds
            behaviorPolicyVersion = 2
        }
        composerTopOffset = max(0, min(200, composerTopOffset))
        clickQuietPeriodMs = max(SkydiveRESettings.quietPeriodMsRange.lowerBound, min(SkydiveRESettings.quietPeriodMsRange.upperBound, clickQuietPeriodMs))
        pointerQuietPeriodMs = max(SkydiveRESettings.quietPeriodMsRange.lowerBound, min(SkydiveRESettings.quietPeriodMsRange.upperBound, pointerQuietPeriodMs))
        keyboardQuietPeriodMs = max(SkydiveRESettings.quietPeriodMsRange.lowerBound, min(SkydiveRESettings.quietPeriodMsRange.upperBound, keyboardQuietPeriodMs))
        recordingRotationMinutes = max(1, min(240, recordingRotationMinutes))
        recordingTrailingSeconds = max(0, min(30, recordingTrailingSeconds))
        recordFPS = max(1, min(60, recordFPS))
        recordQuality = max(0.1, min(1.0, recordQuality))
        if !recordingMicGain.isFinite { recordingMicGain = 1.0 }
        if !recordingSystemGain.isFinite { recordingSystemGain = 1.0 }
        recordingMicGain = max(0.0, min(2.0, recordingMicGain))
        recordingSystemGain = max(0.0, min(2.0, recordingSystemGain))
        // 旧字段与新 audioMode 保持同步（兼容旧读取方与旧 JSON 迁移）。
        includeMicrophoneInRecordings = recordingAudioMode.includesMicrophone
        if !textEventDelayMs.isFinite { textEventDelayMs = 0.25 }
        textEventDelayMs = max(SkydiveRESettings.textEventDelayMsRange.lowerBound, min(SkydiveRESettings.textEventDelayMsRange.upperBound, textEventDelayMs))
        // 旧实验字段已不再有 UI/行为；旧配置里的 true 归一为 false。
        virtualMouseInput = false
        remoteQuality = max(0.1, min(1.0, remoteQuality))
        audioInputDevice = audioInputDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        displayUUID = displayUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        continuousCaptureFPS = max(ContinuousCaptureConfig.fpsRange.lowerBound, min(ContinuousCaptureConfig.fpsRange.upperBound, continuousCaptureFPS))
        continuousCaptureMaxEdge = max(ContinuousCaptureConfig.maxLongEdgeRange.lowerBound, min(ContinuousCaptureConfig.maxLongEdgeRange.upperBound, continuousCaptureMaxEdge))
        if !continuousCaptureQuality.isFinite { continuousCaptureQuality = 0.7 }
        continuousCaptureQuality = max(ContinuousCaptureConfig.jpegQualityRange.lowerBound, min(ContinuousCaptureConfig.jpegQualityRange.upperBound, continuousCaptureQuality))
        // 设置页已极简化为只配置模型：隐藏的行为项统一使用通用默认值，避免旧严格配置继续生效；
        // Composer 的推理档位是显式用户选择，重启后保留，不在这里重置；仅调整行为项，绝不改动 model/ASR 配置与 API Key。
        modelSpeed = .unlimited
        autoSafetyReviewEnabled = true
        safetyReviewStrictness = .standard
        clickQuietPeriodMs = 0
        pointerQuietPeriodMs = 0
        keyboardQuietPeriodMs = 0
        keepFocusInSkydive = true
        typeToSkydiveWhileRunning = true
        dryRunByDefault = false
        let launcher = KeyCombo(keyCode: launcherShortcutKeyCode, modifiers: launcherShortcutModifiers)
        if !launcher.isUsable || launcher.conflicts(with: KeyCombo(keyCode: stopShortcutKeyCode, modifiers: stopShortcutModifiers)) {
            launcherShortcutKeyCode = KeyCombo.defaultLauncher.keyCode
            launcherShortcutModifiers = KeyCombo.defaultLauncher.modifiers
        }
        let stop = KeyCombo(keyCode: stopShortcutKeyCode, modifiers: stopShortcutModifiers)
        if !stop.isUsable || stop.conflicts(with: KeyCombo(keyCode: launcherShortcutKeyCode, modifiers: launcherShortcutModifiers)) {
            stopShortcutKeyCode = KeyCombo.defaultStop.keyCode
            stopShortcutModifiers = KeyCombo.defaultStop.modifiers
        }
        if recordingsDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            recordingsDirectory = SkydiveRESettings.defaultRecordingsDirectory
        }
        notesDirectory = notesDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        notesContextMaxChars = max(0, min(20000, notesContextMaxChars))
        accessibilityContextMaxChars = max(0, min(20000, accessibilityContextMaxChars))
        if !speechRate.isFinite || speechRate <= 0 { speechRate = 0.5 }
        speechRate = max(0.1, min(1.0, speechRate))
        if !speechVolume.isFinite { speechVolume = 1.0 }
        speechVolume = max(0.0, min(1.0, speechVolume))
        speechVoice = speechVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        speechMaxChars = max(SpeechTextSanitizer.maxCharsRange.lowerBound, min(SpeechTextSanitizer.maxCharsRange.upperBound, speechMaxChars))
        asrBaseURL = asrBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !asrBaseURL.isEmpty { asrBaseURL = ASRConfig.normalizedBase(asrBaseURL) }
        asrWSURL = asrWSURL.trimmingCharacters(in: .whitespacesAndNewlines)
        asrModel = asrModel.trimmingCharacters(in: .whitespacesAndNewlines)
        asrAPIKey = asrAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        asrLanguage = asrLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if asrLanguage.isEmpty { asrLanguage = "zh-CN" }
        if !asrTimeoutSeconds.isFinite { asrTimeoutSeconds = SkydiveRESettings.defaultASRTimeoutSeconds }
        asrTimeoutSeconds = max(ASRConfigDraft.timeoutRange.lowerBound, min(ASRConfigDraft.timeoutRange.upperBound, asrTimeoutSeconds))
        asrSampleRate = max(8000, min(48000, asrSampleRate))
        asrFormat = asrFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        if asrFormat.isEmpty { asrFormat = StreamingASRConfig.defaultFormat }
        asrChannels = max(1, min(2, asrChannels))
    }
}

public final class SettingsStore {
    public let path: String
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.settings")
    private var cached: SkydiveRESettings
    private var lastAuditStorage: String?

    /// 最近一次迁移/保存审计信息（成功时通常为 nil；回写失败时保留说明供诊断/测试读取）。
    public var lastAuditMessage: String? {
        queue.sync { lastAuditStorage }
    }

    public init(path: String? = nil) {
        let env = ProcessInfo.processInfo.environment
        let usingDefaultPath = path == nil && env["SKYDIVE_SETTINGS"] == nil
        if usingDefaultPath {
            LegacyDataMigration.migrateIfNeeded()
        }
        var resolved = path
            ?? env["SKYDIVE_SETTINGS"]
            ?? (AppPaths.homeDirectory + "/.config/skydive-re/settings.json")
        if usingDefaultPath {
            resolved = LegacyDataMigration.readablePath(
                new: resolved,
                legacy: LegacyDataMigration.legacyConfigPath("settings.json")
            )
        }
        self.path = resolved
        let rawData = try? Data(contentsOf: URL(fileURLWithPath: resolved))
        let rawVersion: Int = {
            guard let rawData,
                  let object = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
                  let number = object["behaviorPolicyVersion"] as? NSNumber else {
                return 0
            }
            return number.intValue
        }()
        let decoded = SettingsStore.read(from: resolved)
        self.cached = decoded
        if rawData != nil, rawVersion < 2 {
            // 旧配置首次加载：迁移后的值只在内存中还不够，必须原子回写并带 v2 标记，避免以后重复迁移。
            if persist(decoded) {
                lastAuditStorage = "settings behaviorPolicyVersion migrated \(rawVersion) -> 2 (pauseOnPhysicalInput=true, confirmationTimeoutSeconds=15)"
            } else {
                lastAuditStorage = "settings behaviorPolicyVersion migration persist failed (kept in-memory values; will retry next launch)"
            }
        }
    }

    public static func read(from path: String) -> SkydiveRESettings {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = try? JSONDecoder().decode(SkydiveRESettings.self, from: data) else {
            return SkydiveRESettings()
        }
        var settings = decoded
        settings.normalize()
        return settings
    }

    public var settings: SkydiveRESettings {
        queue.sync { cached }
    }

    @discardableResult
    public func update(_ mutate: (inout SkydiveRESettings) -> Void) -> SkydiveRESettings {
        queue.sync {
            var next = cached
            mutate(&next)
            next.normalize()
            cached = next
            persist(next)
            return next
        }
    }

    public func save(_ settings: SkydiveRESettings) {
        queue.sync {
            var next = settings
            next.normalize()
            cached = next
            persist(next)
        }
    }

    public func resetToDefaults() -> SkydiveRESettings {
        let defaults = SkydiveRESettings()
        save(defaults)
        return defaults
    }

    @discardableResult
    private func persist(_ settings: SkydiveRESettings) -> Bool {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            // 先写同目录临时文件并设 0600，再原子替换目标，避免短暂出现宽松权限。
            try data.write(to: tempURL, options: [])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: url)
            }
            // 设置文件可能包含模型 API Key：最终文件始终收紧为仅当前用户可读写（0600）。
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            // 设置保存失败不应让 UI 崩溃；保留内存值并记录审计，下次启动可重试。
            try? FileManager.default.removeItem(at: tempURL)
            lastAuditStorage = "settings persist failed: \(error.localizedDescription)"
            return false
        }
    }
}
