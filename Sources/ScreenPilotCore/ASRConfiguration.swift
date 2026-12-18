import Foundation

/// 语音识别（ASR）工作模式。
public enum ASRMode: String, Codable, CaseIterable, Sendable {
    case off
    case systemSpeech
    case batchHTTP
    case streamingWS

    public var title: String {
        switch self {
        case .off: return "关闭（仅文字输入）"
        case .systemSpeech: return "macOS 系统语音识别"
        case .batchHTTP: return "OpenAI 兼容整段转写"
        case .streamingWS: return "流式 WebSocket ASR（可回退整段 HTTP）"
        }
    }

    public var detail: String {
        switch self {
        case .off:
            return "不启用语音输入；所有功能仍可通过键盘文字输入使用。"
        case .systemSpeech:
            return "使用 macOS 公开 Speech/SFSpeechRecognizer API，优先本机识别；首次使用语音时才请求系统权限。"
        case .batchHTTP:
            return "录音结束后通过 POST /v1/audio/transcriptions（multipart）整段转写；可接自建或本地 OpenAI 兼容服务。"
        case .streamingWS:
            return "录音过程中通过 WebSocket 流式转写；可选配置整段 HTTP 兜底，在流式不可达时自动切换。"
        }
    }
}

public enum ASRConfigValidationError: Error, LocalizedError, Equatable {
    case emptyBaseURL
    case invalidBaseURL(String)
    case emptyWSURL
    case invalidWSURL(String)
    case emptyModel
    case emptyAPIKey
    case invalidStreamProtocol(String)
    case invalidTimeout(String)
    case timeoutOutOfRange

    public var errorDescription: String? {
        switch self {
        case .emptyBaseURL:
            return "OpenAI 兼容整段转写需要填写 Base URL（例如 http://127.0.0.1:18300）"
        case .invalidBaseURL(let value):
            return "ASR Base URL 无效：\(value)；需要 http/https 地址，且不能指向 OpenAI/ChatGPT 官方端点"
        case .emptyWSURL:
            return "流式 WebSocket ASR 需要填写 WebSocket 地址（例如 ws://127.0.0.1:18310/v1/streaming-asr）"
        case .invalidWSURL(let value):
            return "流式 WebSocket ASR 地址无效：\(value)；需要 ws/wss 地址，且不能指向 OpenAI/ChatGPT 官方端点"
        case .emptyModel:
            return "需要填写 ASR 模型名称（本地无模型要求的服务可填任意占位名称，如 your-asr-model）"
        case .emptyAPIKey:
            return "需要填写 ASR API Key（OpenAI 兼容服务通常必填；本地无鉴权服务可填任意占位名称，如 local-key）"
        case .invalidStreamProtocol(let detail):
            return "流式 ASR 协议参数无效：\(detail)"
        case .invalidTimeout(let value):
            return "ASR 超时必须是数字（秒）: \(value)"
        case .timeoutOutOfRange:
            return "ASR 超时必须介于 1–600 秒之间"
        }
    }
}

/// 设置窗口“语音识别（ASR）”表单草稿：负责校验与写入 ScreenPilotSettings。
public struct ASRConfigDraft: Equatable, Sendable {
    public static let timeoutRange: ClosedRange<Double> = 1...600

    public var mode: ASRMode
    public var baseURL: String
    public var wsURL: String
    public var model: String
    public var apiKey: String
    public var language: String
    public var timeoutSeconds: Double
    public var fallbackEnabled: Bool
    public var clearStoredKey: Bool
    /// 设置文件中或环境中已有可用 Key（留空保存时视为保留）。
    public var hasExistingKey: Bool
    public var streamSampleRate: Int
    public var streamFormat: String
    public var streamChannels: Int

    public init(
        mode: ASRMode,
        baseURL: String = "",
        wsURL: String = "",
        model: String = "",
        apiKey: String = "",
        language: String = "zh-CN",
        timeoutSeconds: Double = 15,
        fallbackEnabled: Bool = true,
        clearStoredKey: Bool = false,
        hasExistingKey: Bool = false,
        streamSampleRate: Int = StreamingASRConfig.defaultSampleRate,
        streamFormat: String = StreamingASRConfig.defaultFormat,
        streamChannels: Int = StreamingASRConfig.defaultChannels
    ) {
        self.mode = mode
        self.baseURL = baseURL
        self.wsURL = wsURL
        self.model = model
        self.apiKey = apiKey
        self.language = language
        self.timeoutSeconds = timeoutSeconds
        self.fallbackEnabled = fallbackEnabled
        self.clearStoredKey = clearStoredKey
        self.hasExistingKey = hasExistingKey
        self.streamSampleRate = streamSampleRate
        self.streamFormat = streamFormat
        self.streamChannels = streamChannels
    }

    public static func fromForm(
        mode: ASRMode,
        baseURL: String,
        wsURL: String,
        model: String,
        apiKey: String,
        language: String,
        timeoutText: String,
        fallbackEnabled: Bool,
        clearStoredKey: Bool,
        hasExistingKey: Bool = false,
        streamSampleRate: Int = StreamingASRConfig.defaultSampleRate,
        streamFormat: String = StreamingASRConfig.defaultFormat,
        streamChannels: Int = StreamingASRConfig.defaultChannels
    ) throws -> ASRConfigDraft {
        let timeoutTrim = timeoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let timeout = Double(timeoutTrim), timeout.isFinite else {
            throw ASRConfigValidationError.invalidTimeout(timeoutTrim)
        }
        let draft = ASRConfigDraft(
            mode: mode,
            baseURL: baseURL,
            wsURL: wsURL,
            model: model,
            apiKey: apiKey,
            language: language,
            timeoutSeconds: timeout,
            fallbackEnabled: fallbackEnabled,
            clearStoredKey: clearStoredKey,
            hasExistingKey: hasExistingKey,
            streamSampleRate: streamSampleRate,
            streamFormat: streamFormat,
            streamChannels: streamChannels
        )
        return try draft.validated()
    }

    public func validated() throws -> ASRConfigDraft {
        guard timeoutSeconds.isFinite else { throw ASRConfigValidationError.invalidTimeout("\(timeoutSeconds)") }
        guard ASRConfigDraft.timeoutRange.contains(timeoutSeconds) else { throw ASRConfigValidationError.timeoutOutOfRange }

        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedWS = wsURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFormat = streamFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8000...48000).contains(streamSampleRate) else {
            throw ASRConfigValidationError.invalidStreamProtocol("采样率需在 8000–48000 Hz 之间")
        }
        guard (1...2).contains(streamChannels) else {
            throw ASRConfigValidationError.invalidStreamProtocol("声道数需为 1 或 2")
        }
        guard !trimmedFormat.isEmpty else {
            throw ASRConfigValidationError.invalidStreamProtocol("格式不能为空（默认 pcm_s16le）")
        }

        // 任何非空 URL 都做基础合法性检查，避免保存后才发现错误。
        if !trimmedBase.isEmpty {
            do {
                _ = try ASRConfig(baseURL: trimmedBase, model: trimmedModel.isEmpty ? "placeholder" : trimmedModel).validateBaseURL()
            } catch {
                throw ASRConfigValidationError.invalidBaseURL(trimmedBase)
            }
        }
        if !trimmedWS.isEmpty {
            do {
                _ = try StreamingASRConfig(wsURL: trimmedWS, model: trimmedModel.isEmpty ? "placeholder" : trimmedModel).validatedURL()
            } catch {
                throw ASRConfigValidationError.invalidWSURL(trimmedWS)
            }
        }

        switch mode {
        case .off, .systemSpeech:
            break
        case .batchHTTP:
            guard !trimmedBase.isEmpty else { throw ASRConfigValidationError.emptyBaseURL }
            guard !trimmedModel.isEmpty else { throw ASRConfigValidationError.emptyModel }
            guard !trimmedKey.isEmpty || hasExistingKey || clearStoredKey else { throw ASRConfigValidationError.emptyAPIKey }
        case .streamingWS:
            guard !trimmedWS.isEmpty else { throw ASRConfigValidationError.emptyWSURL }
            guard !trimmedModel.isEmpty else { throw ASRConfigValidationError.emptyModel }
            guard !trimmedKey.isEmpty || hasExistingKey || clearStoredKey else { throw ASRConfigValidationError.emptyAPIKey }
        }

        var copy = self
        copy.baseURL = trimmedBase.isEmpty ? "" : ASRConfig.normalizedBase(trimmedBase)
        copy.wsURL = trimmedWS
        copy.model = trimmedModel
        copy.apiKey = trimmedKey
        copy.language = trimmedLanguage.isEmpty ? "zh-CN" : trimmedLanguage
        copy.streamFormat = trimmedFormat
        return copy
    }

    /// 兼容旧调用：Key 校验已由 validated() 负责，不再单独返回弱提示。
    public var apiKeyWarning: String? { nil }
}

public extension ScreenPilotSettings {
    mutating func applyASRConfig(_ draft: ASRConfigDraft) {
        let cleaned = (try? draft.validated()) ?? draft
        asrMode = cleaned.mode
        asrBaseURL = cleaned.baseURL
        asrWSURL = cleaned.wsURL
        asrModel = cleaned.model
        if !cleaned.apiKey.isEmpty {
            asrAPIKey = cleaned.apiKey
        } else if cleaned.clearStoredKey {
            asrAPIKey = ""
        }
        asrLanguage = cleaned.language
        asrTimeoutSeconds = cleaned.timeoutSeconds
        asrFallbackEnabled = cleaned.fallbackEnabled
        asrSampleRate = cleaned.streamSampleRate
        asrFormat = cleaned.streamFormat
        asrChannels = cleaned.streamChannels
    }
}

/// 解析后的有效 ASR 配置（供 UI/CLI/语音控制器使用；不包含任何内置内部地址）。
public struct EffectiveASRConfiguration: Equatable, Sendable {
    public let mode: ASRMode
    public let batch: ASRConfig
    public let streaming: StreamingASRConfig
    public let language: String
    public let fallbackEnabled: Bool
    public let fallbackBatch: ASRConfig?

    public init(
        mode: ASRMode,
        batch: ASRConfig,
        streaming: StreamingASRConfig,
        language: String,
        fallbackEnabled: Bool,
        fallbackBatch: ASRConfig?
    ) {
        self.mode = mode
        self.batch = batch
        self.streaming = streaming
        self.language = language
        self.fallbackEnabled = fallbackEnabled
        self.fallbackBatch = fallbackBatch
    }
}

public enum ASRConfigLoader {
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        settings: ScreenPilotSettings? = nil
    ) -> EffectiveASRConfiguration {
        let envBase = clean(environment["SKYDIVE_ASR_BASE"])
        let envWS = clean(environment["SKYDIVE_ASR_WS"])
        let envModel = clean(environment["SKYDIVE_ASR_MODEL"])
        let envKey = clean(environment["SKYDIVE_ASR_KEY"])
        let envLanguage = clean(environment["SKYDIVE_ASR_LANGUAGE"])
        let envTimeout = environment["SKYDIVE_ASR_TIMEOUT_SECONDS"].flatMap { Double($0) }

        let mode = resolveMode(environment: environment, settings: settings, envBase: envBase, envWS: envWS)

        let base = clean(settings?.asrBaseURL) ?? envBase ?? ""
        let ws = clean(settings?.asrWSURL)
            ?? envWS
            ?? ((mode == .streamingWS && clean(environment["SKYDIVE_ASR_MODE"])?.lowercased() == "streaming")
                ? StreamingASRConfig.defaultWSURL
                : "")
        let model = clean(settings?.asrModel) ?? envModel ?? ASRConfig.defaultModel
        let key = clean(settings?.asrAPIKey) ?? envKey
        let language = clean(settings?.asrLanguage) ?? envLanguage ?? "zh-CN"
        let timeout: Double = {
            if let settings, settings.asrTimeoutSeconds != ScreenPilotSettings.defaultASRTimeoutSeconds, settings.asrTimeoutSeconds.isFinite {
                return settings.asrTimeoutSeconds
            }
            return envTimeout ?? ScreenPilotSettings.defaultASRTimeoutSeconds
        }()
        let fallbackEnabled: Bool = {
            let raw = clean(environment["SKYDIVE_ASR_FALLBACK"])?.lowercased()
            let envOff = raw == "off" || raw == "none" || raw == "0" || raw == "false"
            if let settings, settings.asrMode != nil {
                return settings.asrFallbackEnabled
            }
            return !envOff
        }()

        let batch = ASRConfig(
            baseURL: base,
            model: model,
            apiKey: key,
            timeoutSeconds: timeout,
            language: language
        )
        let useSettingsProtocol = settings?.asrMode != nil
        let sampleRate = useSettingsProtocol ? (settings?.asrSampleRate ?? StreamingASRConfig.defaultSampleRate) : (environment["SKYDIVE_ASR_SAMPLE_RATE"].flatMap { Int($0) } ?? StreamingASRConfig.defaultSampleRate)
        let format = useSettingsProtocol ? (clean(settings?.asrFormat) ?? StreamingASRConfig.defaultFormat) : (clean(environment["SKYDIVE_ASR_FORMAT"]) ?? StreamingASRConfig.defaultFormat)
        let channels = useSettingsProtocol ? (settings?.asrChannels ?? StreamingASRConfig.defaultChannels) : (environment["SKYDIVE_ASR_CHANNELS"].flatMap { Int($0) } ?? StreamingASRConfig.defaultChannels)
        let streaming = StreamingASRConfig(
            wsURL: ws,
            sampleRate: max(8000, min(48000, sampleRate)),
            format: format,
            channels: max(1, min(2, channels)),
            timeoutSeconds: environment["SKYDIVE_ASR_WS_TIMEOUT_SECONDS"].flatMap { Double($0) } ?? StreamingASRConfig.defaultTimeoutSeconds,
            vadSilenceSeconds: environment["SKYDIVE_ASR_VAD_SILENCE_SECONDS"].flatMap { Double($0) } ?? StreamingASRConfig.defaultVADSilenceSeconds,
            vadThreshold: environment["SKYDIVE_ASR_VAD_THRESHOLD"].flatMap { Double($0) } ?? StreamingASRConfig.defaultVADThreshold,
            model: model
        )
        let fallback: ASRConfig? = (mode == .streamingWS && fallbackEnabled && !base.isEmpty) ? batch : nil
        return EffectiveASRConfiguration(
            mode: mode,
            batch: batch,
            streaming: streaming,
            language: language,
            fallbackEnabled: fallbackEnabled,
            fallbackBatch: fallback
        )
    }

    private static func resolveMode(
        environment: [String: String],
        settings: ScreenPilotSettings?,
        envBase: String?,
        envWS: String?
    ) -> ASRMode {
        if let mode = settings?.asrMode { return mode }
        if let raw = clean(environment["SKYDIVE_ASR_MODE"])?.lowercased() {
            switch raw {
            case "off", "none", "disabled": return .off
            case "system", "speech", "system_speech", "systemspeech": return .systemSpeech
            case "batch", "http", "batchhttp": return .batchHTTP
            case "streaming", "ws", "streamingws": return .streamingWS
            default: break
            }
        }
        if let settings {
            let hasFields = clean(settings.asrBaseURL) != nil || clean(settings.asrWSURL) != nil
                || clean(settings.asrModel) != nil || clean(settings.asrAPIKey) != nil
            if hasFields {
                return clean(settings.asrWSURL) != nil && clean(settings.asrBaseURL) == nil ? .streamingWS : .batchHTTP
            }
        }
        if envWS != nil { return .streamingWS }
        if envBase != nil { return .batchHTTP }
        return .off
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
