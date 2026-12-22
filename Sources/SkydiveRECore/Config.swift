import Foundation

public enum ConfigError: Error, LocalizedError, Equatable {
    case invalidBaseURL(String)
    case forbiddenBaseURL(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let value):
            return "无效的 API Base URL: \(value)"
        case .forbiddenBaseURL(let value):
            return "拒绝的 API Base URL（不允许 OpenAI/ChatGPT 官方端点）：\(value)"
        }
    }
}

public enum ModelConfigValidationError: Error, LocalizedError, Equatable {
    case emptyBaseURL
    case invalidBaseURL(String)
    case forbiddenBaseURL(String)
    case emptyModel
    case invalidTimeout(String)
    case timeoutOutOfRange
    case invalidMaxRetries(String)
    case maxRetriesOutOfRange
    case clearKeyWithNewKey

    public var errorDescription: String? {
        switch self {
        case .emptyBaseURL:
            return "接口地址 Base URL 不能为空（默认 \(AppConfig.defaultBase)）"
        case .invalidBaseURL(let value):
            return "无效的接口地址 Base URL: \(value)"
        case .forbiddenBaseURL(let value):
            return "接口地址 Base URL 必须是 http/https 地址且不能指向 OpenAI/ChatGPT 官方端点: \(value)"
        case .emptyModel:
            return "模型名称不能为空（默认 \(AppConfig.defaultModel)）"
        case .invalidTimeout(let value):
            return "请求超时必须是数字（秒）: \(value)"
        case .timeoutOutOfRange:
            return "请求超时需在 1–600 秒之间"
        case .invalidMaxRetries(let value):
            return "最大重试次数必须是整数: \(value)"
        case .maxRetriesOutOfRange:
            return "最大重试次数需在 0–5 之间"
        case .clearKeyWithNewKey:
            return "已勾选清除保存的 API Key，请先取消勾选再输入新的 Key"
        }
    }
}

/// 设置窗口“模型配置”表单草稿：负责清洗、校验与写入 SkydiveRESettings。
/// apiKey 为空表示“不修改已保存的 Key”；不会出现在日志或错误文案中。
public struct ModelConfigDraft: Equatable, Sendable {
    public static let timeoutRange: ClosedRange<Double> = 1...600
    public static let maxRetriesRange: ClosedRange<Int> = 0...5

    public var baseURL: String
    public var model: String
    public var apiKey: String
    public var timeoutSeconds: Double
    public var maxRetries: Int
    public var clearStoredKey: Bool

    public init(
        baseURL: String,
        model: String,
        apiKey: String = "",
        timeoutSeconds: Double = AppConfig.defaultTimeoutSeconds,
        maxRetries: Int = AppConfig.defaultMaxRetries,
        clearStoredKey: Bool = false
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.timeoutSeconds = timeoutSeconds
        self.maxRetries = maxRetries
        self.clearStoredKey = clearStoredKey
    }

    /// 从表单文本解析并校验；错误文案为中文且绝不包含 API Key。
    public static func fromForm(
        baseURL: String,
        model: String,
        apiKey: String,
        timeoutText: String,
        maxRetriesText: String,
        clearStoredKey: Bool
    ) throws -> ModelConfigDraft {
        let timeoutTrim = timeoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let timeout = Double(timeoutTrim), timeout.isFinite else {
            throw ModelConfigValidationError.invalidTimeout(timeoutTrim)
        }
        let retriesTrim = maxRetriesText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let retries = Int(retriesTrim) else {
            throw ModelConfigValidationError.invalidMaxRetries(retriesTrim)
        }
        let draft = ModelConfigDraft(
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            timeoutSeconds: timeout,
            maxRetries: retries,
            clearStoredKey: clearStoredKey
        )
        return try draft.validated()
    }

    public func validated() throws -> ModelConfigDraft {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else { throw ModelConfigValidationError.emptyBaseURL }
        do {
            let url = try AppConfig.validateBaseURL(trimmedBase)
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                // 校验通过
            } else {
                throw ModelConfigValidationError.invalidBaseURL(trimmedBase)
            }
        } catch let error as ConfigError {
            switch error {
            case .invalidBaseURL(let value): throw ModelConfigValidationError.invalidBaseURL(value)
            case .forbiddenBaseURL(let value): throw ModelConfigValidationError.forbiddenBaseURL(value)
            }
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { throw ModelConfigValidationError.emptyModel }
        guard timeoutSeconds.isFinite else { throw ModelConfigValidationError.invalidTimeout("\(timeoutSeconds)") }
        guard ModelConfigDraft.timeoutRange.contains(timeoutSeconds) else { throw ModelConfigValidationError.timeoutOutOfRange }
        guard ModelConfigDraft.maxRetriesRange.contains(maxRetries) else { throw ModelConfigValidationError.maxRetriesOutOfRange }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if clearStoredKey && !trimmedKey.isEmpty { throw ModelConfigValidationError.clearKeyWithNewKey }
        var copy = self
        copy.baseURL = AppConfig.normalizedBase(trimmedBase)
        copy.model = trimmedModel
        copy.apiKey = trimmedKey
        return copy
    }
}

/// 运行配置：Base URL / 模型 / API Key。
/// 不包含也不调用任何 OpenAI 官方账号、ChatGPT 登录或 OpenAI 官方端点逻辑。
public struct AppConfig: Equatable, Sendable {
    public static let defaultBase = "http://127.0.0.1:3000/v1"
    public static let defaultModel = "your-model"
    public static let defaultTimeoutSeconds: TimeInterval = 60
    public static let defaultMaxRetries: Int = 2

    public var apiBase: String
    public var model: String
    public var apiKey: String?
    public var timeoutSeconds: TimeInterval
    public var maxRetries: Int
    /// DeepSeek 系列默认关闭思考输出，避免上游只输出 reasoning 而 content 为空。
    public var disableThinking: Bool
    /// 可选兜底端点/模型/Key；fallbackModel 非空时生效。
    public var fallbackApiBase: String?
    public var fallbackModel: String?
    public var fallbackAPIKey: String?

    public init(
        apiBase: String = AppConfig.defaultBase,
        model: String = AppConfig.defaultModel,
        apiKey: String? = nil,
        timeoutSeconds: TimeInterval = AppConfig.defaultTimeoutSeconds,
        maxRetries: Int = AppConfig.defaultMaxRetries,
        disableThinking: Bool = true,
        fallbackApiBase: String? = nil,
        fallbackModel: String? = nil,
        fallbackAPIKey: String? = nil
    ) {
        self.apiBase = AppConfig.normalizedBase(apiBase)
        self.model = model
        self.apiKey = apiKey
        self.timeoutSeconds = timeoutSeconds
        self.maxRetries = maxRetries
        self.disableThinking = disableThinking
        self.fallbackApiBase = fallbackApiBase.map(AppConfig.normalizedBase)
        self.fallbackModel = fallbackModel
        self.fallbackAPIKey = fallbackAPIKey
    }

    /// 日志/终端输出用：永不返回 Key 明文。
    public var redactedSummary: String {
        let keyState = (apiKey?.isEmpty == false) ? "已配置（已隐藏）" : "未配置"
        let fallbackState: String
        if let fallbackModel, !fallbackModel.isEmpty {
            let fallbackBaseText = (fallbackApiBase?.isEmpty == false ? fallbackApiBase! : apiBase)
            let fallbackKeyState = (fallbackAPIKey?.isEmpty == false || apiKey?.isEmpty == false) ? "已配置（已隐藏）" : "未配置"
            fallbackState = " fallback=\(fallbackModel)@\(fallbackBaseText)(key=\(fallbackKeyState))"
        } else {
            fallbackState = ""
        }
        return "base=\(apiBase) model=\(model) key=\(keyState) timeout=\(Int(timeoutSeconds))s retries=\(maxRetries) thinking=\(disableThinking ? "disabled" : "default")\(fallbackState)"
    }

    /// 主模型所有空正文变体耗尽后使用的兜底配置；未配置 fallbackModel 时返回 nil。
    public var fallbackConfiguration: AppConfig? {
        guard let rawModel = fallbackModel?.trimmingCharacters(in: .whitespacesAndNewlines), !rawModel.isEmpty else {
            return nil
        }
        let rawBase = fallbackApiBase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedBase = rawBase.isEmpty ? apiBase : AppConfig.normalizedBase(rawBase)
        guard (try? AppConfig.validateBaseURL(resolvedBase)) != nil else { return nil }
        let rawFallbackKey = fallbackAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedKey = rawFallbackKey.isEmpty ? apiKey : rawFallbackKey
        return AppConfig(
            apiBase: resolvedBase,
            model: rawModel,
            apiKey: resolvedKey,
            timeoutSeconds: timeoutSeconds,
            maxRetries: maxRetries,
            disableThinking: disableThinking
        )
    }

    public static func normalizedBase(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    /// 允许任意本地或自建的 OpenAI 兼容 HTTP(S) 端点（默认 http://127.0.0.1:3000/v1）。
    /// 明确拒绝 OpenAI/ChatGPT 官方端点，保持本项目“仅使用用户自有/本地模型服务”的边界。
    public static func validateBaseURL(_ raw: String) throws -> URL {
        let normalized = normalizedBase(raw)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            throw ConfigError.invalidBaseURL(raw)
        }
        if host.contains("openai.com") || host.contains("chatgpt.com") {
            throw ConfigError.forbiddenBaseURL(raw)
        }
        return url
    }

    public var chatCompletionsURL: URL? {
        let base = AppConfig.normalizedBase(apiBase)
        if base.hasSuffix("/chat/completions") {
            return URL(string: base)
        }
        return URL(string: base + "/chat/completions")
    }

    public var responsesURL: URL? {
        let base = AppConfig.normalizedBase(apiBase)
        if base.hasSuffix("/responses") {
            return URL(string: base)
        }
        return URL(string: base + "/responses")
    }

    /// 从设置窗口、环境变量和本地配置加载：
    /// 优先级（字段非空时）：设置窗口模型配置 > 环境变量 > ~/.config/skydive-re/config.json（或 SKYDIVE_CONFIG）
    ///        > 默认值。
    /// 超时/重试仅在设置窗口改为非默认值时覆盖环境变量；保持默认时仍尊重环境变量。
    /// 环境变量：SKYDIVE_API_BASE、SKYDIVE_MODEL、SKYDIVE_API_KEY。
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        configFilePath: String? = nil,
        settings: SkydiveRESettings? = nil
    ) throws -> AppConfig {
        let env = environment
        let usingDefaultPath = configFilePath == nil && env["SKYDIVE_CONFIG"] == nil
        if usingDefaultPath {
            LegacyDataMigration.migrateIfNeeded()
        }
        var configPath = configFilePath ?? env["SKYDIVE_CONFIG"] ?? (AppPaths.homeDirectory + "/.config/skydive-re/config.json")
        if usingDefaultPath {
            configPath = LegacyDataMigration.readablePath(
                new: configPath,
                legacy: LegacyDataMigration.legacyConfigPath("config.json")
            )
        }
        let json = loadJSONConfig(path: configPath)

        let base = nonEmpty(settings?.modelBaseURL)
            ?? nonEmpty(env["SKYDIVE_API_BASE"])
            ?? nonEmpty(json["api_base"] as? String)
            ?? nonEmpty(json["apiBase"] as? String)
            ?? defaultBase
        _ = try validateBaseURL(base)

        let model = nonEmpty(settings?.modelName)
            ?? nonEmpty(env["SKYDIVE_MODEL"])
            ?? nonEmpty(json["model"] as? String)
            ?? defaultModel

        let key = nonEmpty(settings?.modelAPIKey)
            ?? nonEmpty(env["SKYDIVE_API_KEY"])
            ?? nonEmpty(json["api_key"] as? String)
            ?? nonEmpty(json["apiKey"] as? String)

        var timeout = env["SKYDIVE_TIMEOUT_SECONDS"].flatMap { Double($0) } ?? defaultTimeoutSeconds
        if let settings, settings.modelTimeoutSeconds != defaultTimeoutSeconds, settings.modelTimeoutSeconds.isFinite {
            timeout = settings.modelTimeoutSeconds
        }
        var retries = env["SKYDIVE_MAX_RETRIES"].flatMap { Int($0) } ?? defaultMaxRetries
        if let settings, settings.modelMaxRetries != defaultMaxRetries {
            retries = settings.modelMaxRetries
        }
        let disableThinking: Bool
        if let settings {
            disableThinking = settings.modelDisableThinking
        } else if let raw = env["SKYDIVE_DISABLE_THINKING"] {
            disableThinking = !["0", "false", "no", "off"].contains(raw.lowercased())
        } else {
            disableThinking = true
        }
        let fallbackBaseRaw = nonEmpty(settings?.fallbackBaseURL) ?? nonEmpty(env["SKYDIVE_FALLBACK_API_BASE"])
        let fallbackBase: String?
        if let fallbackBaseRaw, (try? AppConfig.validateBaseURL(fallbackBaseRaw)) != nil {
            fallbackBase = AppConfig.normalizedBase(fallbackBaseRaw)
        } else {
            fallbackBase = nil
        }
        let fallbackModel = nonEmpty(settings?.fallbackModel) ?? nonEmpty(env["SKYDIVE_FALLBACK_MODEL"])
        let fallbackKey = nonEmpty(settings?.fallbackAPIKey) ?? nonEmpty(env["SKYDIVE_FALLBACK_API_KEY"])

        return AppConfig(
            apiBase: base,
            model: model,
            apiKey: key,
            timeoutSeconds: timeout,
            maxRetries: max(0, min(retries, 5)),
            disableThinking: disableThinking,
            fallbackApiBase: fallbackBase,
            fallbackModel: fallbackModel,
            fallbackAPIKey: fallbackKey
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func loadJSONConfig(path: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            return [:]
        }
        return dict
    }

}
