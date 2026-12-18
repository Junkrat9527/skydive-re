using System.Globalization;
using System.Text.Json;

namespace SkydiveRE.Core;

public enum ConfigErrorKind
{
    InvalidBaseURL,
    ForbiddenBaseURL
}

public sealed class ConfigException : Exception
{
    public ConfigErrorKind Kind { get; }
    public string Value { get; }

    public ConfigException(ConfigErrorKind kind, string value)
        : base(kind == ConfigErrorKind.ForbiddenBaseURL
            ? $"拒绝的 API Base URL（不允许官方端点）：{value}"
            : $"无效的 API Base URL: {value}")
    {
        Kind = kind;
        Value = value;
    }
}

public enum ModelConfigValidationError
{
    EmptyBaseURL,
    InvalidBaseURL,
    ForbiddenBaseURL,
    EmptyModel,
    InvalidTimeout,
    TimeoutOutOfRange,
    InvalidMaxRetries,
    MaxRetriesOutOfRange,
    ClearKeyWithNewKey
}

public sealed class ModelConfigValidationException : Exception
{
    public ModelConfigValidationError Kind { get; }

    public ModelConfigValidationException(ModelConfigValidationError kind, string? detail = null)
        : base(MessageFor(kind, detail))
    {
        Kind = kind;
    }

    public static string MessageFor(ModelConfigValidationError kind, string? detail = null) => kind switch
    {
        ModelConfigValidationError.EmptyBaseURL => $"接口地址 Base URL 不能为空（默认 {AppConfig.DefaultBase}）",
        ModelConfigValidationError.InvalidBaseURL => $"无效的接口地址 Base URL: {detail}",
        ModelConfigValidationError.ForbiddenBaseURL => $"接口地址 Base URL 必须是 http/https 地址且不能指向官方端点: {detail}",
        ModelConfigValidationError.EmptyModel => $"模型名称不能为空（默认 {AppConfig.DefaultModel}）",
        ModelConfigValidationError.InvalidTimeout => $"请求超时必须是数字（秒）: {detail}",
        ModelConfigValidationError.TimeoutOutOfRange => "请求超时需在 1–600 秒之间",
        ModelConfigValidationError.InvalidMaxRetries => $"最大重试次数必须是整数: {detail}",
        ModelConfigValidationError.MaxRetriesOutOfRange => "最大重试次数需在 0–5 之间",
        ModelConfigValidationError.ClearKeyWithNewKey => "已勾选清除保存的 API Key，请先取消勾选再输入新的 Key",
        _ => "模型配置无效"
    };
}

/// <summary>设置页“模型配置”表单草稿：清洗、校验与写入；API Key 不出现在错误文案。</summary>
public sealed record ModelConfigDraft
{
    public static readonly ClosedRange TimeoutRange = new(1, 600);
    public static readonly ClosedRange RetryRange = new(0, 5);

    public string BaseURL { get; init; } = AppConfig.DefaultBase;
    public string Model { get; init; } = AppConfig.DefaultModel;
    public string ApiKey { get; init; } = "";
    public double TimeoutSeconds { get; init; } = AppConfig.DefaultTimeoutSeconds;
    public int MaxRetries { get; init; } = AppConfig.DefaultMaxRetries;
    public bool ClearStoredKey { get; init; }

    public readonly record struct ClosedRange(double Min, double Max)
    {
        public bool Contains(double value) => value >= Min && value <= Max;
    }

    public static ModelConfigDraft FromForm(string baseUrl, string model, string apiKey,
        string timeoutText, string maxRetriesText, bool clearStoredKey)
    {
        var timeoutTrim = timeoutText.Trim();
        if (!double.TryParse(timeoutTrim, NumberStyles.Float, CultureInfo.InvariantCulture, out var timeout) ||
            !double.IsFinite(timeout))
            throw new ModelConfigValidationException(ModelConfigValidationError.InvalidTimeout, timeoutTrim);
        var retryTrim = maxRetriesText.Trim();
        if (!int.TryParse(retryTrim, NumberStyles.Integer, CultureInfo.InvariantCulture, out var retries))
            throw new ModelConfigValidationException(ModelConfigValidationError.InvalidMaxRetries, retryTrim);
        return new ModelConfigDraft
        {
            BaseURL = baseUrl,
            Model = model,
            ApiKey = apiKey,
            TimeoutSeconds = timeout,
            MaxRetries = retries,
            ClearStoredKey = clearStoredKey
        }.Validated();
    }

    public ModelConfigDraft Validated()
    {
        var trimmedBase = BaseURL.Trim();
        if (trimmedBase.Length == 0)
            throw new ModelConfigValidationException(ModelConfigValidationError.EmptyBaseURL);
        try
        {
            AppConfig.ValidateBaseURL(trimmedBase);
        }
        catch (ConfigException ex)
        {
            throw new ModelConfigValidationException(
                ex.Kind == ConfigErrorKind.ForbiddenBaseURL
                    ? ModelConfigValidationError.ForbiddenBaseURL
                    : ModelConfigValidationError.InvalidBaseURL,
                trimmedBase);
        }
        var trimmedModel = Model.Trim();
        if (trimmedModel.Length == 0)
            throw new ModelConfigValidationException(ModelConfigValidationError.EmptyModel);
        if (!double.IsFinite(TimeoutSeconds))
            throw new ModelConfigValidationException(ModelConfigValidationError.InvalidTimeout, "NaN");
        if (!TimeoutRange.Contains(TimeoutSeconds))
            throw new ModelConfigValidationException(ModelConfigValidationError.TimeoutOutOfRange);
        if (MaxRetries < RetryRange.Min || MaxRetries > RetryRange.Max)
            throw new ModelConfigValidationException(ModelConfigValidationError.MaxRetriesOutOfRange);
        var trimmedKey = ApiKey.Trim();
        if (ClearStoredKey && trimmedKey.Length > 0)
            throw new ModelConfigValidationException(ModelConfigValidationError.ClearKeyWithNewKey);
        return this with
        {
            BaseURL = AppConfig.NormalizedBase(trimmedBase),
            Model = trimmedModel,
            ApiKey = trimmedKey
        };
    }
}

/// <summary>模型服务配置，全部来自用户本机设置或环境变量。</summary>
public sealed record AppConfig
{
    public const string DefaultBase = "http://127.0.0.1:3000/v1";
    public const string DefaultModel = "your-model";
    public const double DefaultTimeoutSeconds = 60;
    public const int DefaultMaxRetries = 2;

    public string ApiBase { get; init; } = DefaultBase;
    public string Model { get; init; } = DefaultModel;
    public string? ApiKey { get; init; }
    public double TimeoutSeconds { get; init; } = DefaultTimeoutSeconds;
    public int MaxRetries { get; init; } = DefaultMaxRetries;

    public AppConfig() { }

    public AppConfig(string apiBase, string model, string? apiKey = null,
        double timeoutSeconds = DefaultTimeoutSeconds, int maxRetries = DefaultMaxRetries)
    {
        ApiBase = NormalizedBase(apiBase);
        Model = model;
        ApiKey = string.IsNullOrWhiteSpace(apiKey) ? null : apiKey;
        TimeoutSeconds = timeoutSeconds;
        MaxRetries = maxRetries;
    }

    public string RedactedSummary
    {
        get
        {
            var keyState = string.IsNullOrEmpty(ApiKey) ? "未配置" : "已配置（已隐藏）";
            return $"base={ApiBase} model={Model} key={keyState} timeout={(int)TimeoutSeconds}s retries={MaxRetries}";
        }
    }

    public static string NormalizedBase(string raw) => raw.Trim().TrimEnd('/');

    public static Uri ValidateBaseURL(string raw)
    {
        var normalized = NormalizedBase(raw);
        if (!Uri.TryCreate(normalized, UriKind.Absolute, out var uri) ||
            (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps) ||
            string.IsNullOrWhiteSpace(uri.Host))
            throw new ConfigException(ConfigErrorKind.InvalidBaseURL, raw);
        var host = uri.Host.ToLowerInvariant();
        if (host.Contains("openai.com", StringComparison.Ordinal) ||
            host.Contains("chatgpt.com", StringComparison.Ordinal))
            throw new ConfigException(ConfigErrorKind.ForbiddenBaseURL, raw);
        return uri;
    }

    public Uri? ChatCompletionsURL
    {
        get
        {
            var baseValue = NormalizedBase(ApiBase);
            var target = baseValue.EndsWith("/chat/completions", StringComparison.Ordinal)
                ? baseValue
                : baseValue + "/chat/completions";
            return Uri.TryCreate(target, UriKind.Absolute, out var uri) ? uri : null;
        }
    }

    public Uri? ModelsURL
    {
        get
        {
            var baseValue = NormalizedBase(ApiBase);
            if (baseValue.EndsWith("/chat/completions", StringComparison.Ordinal))
                baseValue = baseValue[..^"/chat/completions".Length];
            var target = baseValue.EndsWith("/models", StringComparison.Ordinal) ? baseValue : baseValue + "/models";
            return Uri.TryCreate(target, UriKind.Absolute, out var uri) ? uri : null;
        }
    }

    /// <summary>优先级：设置页非空字段 &gt; 环境变量 &gt; 本地 config.json &gt; 默认值。</summary>
    public static AppConfig Load(
        IDictionary<string, string>? environment = null,
        string? configFilePath = null,
        SkydiveRESettings? settings = null)
    {
        var env = environment ?? EnvSnapshot();
        var path = configFilePath ?? Environment.GetEnvironmentVariable("SKYDIVE_CONFIG") ?? AppPaths.DefaultConfigFile;
        var json = LoadJson(path);

        static string? NonEmpty(string? v) => string.IsNullOrWhiteSpace(v) ? null : v.Trim();
        string? JsonString(Dictionary<string, JsonElement> map, params string[] keys)
        {
            foreach (var k in keys)
                if (map.TryGetValue(k, out var el) && el.ValueKind == JsonValueKind.String)
                {
                    var v = NonEmpty(el.GetString());
                    if (v is not null) return v;
                }
            return null;
        }

        var baseUrl = NonEmpty(settings?.ModelBaseURL)
            ?? NonEmpty(env.GetValueOrDefault("SKYDIVE_API_BASE"))
            ?? JsonString(json, "api_base", "apiBase")
            ?? DefaultBase;
        ValidateBaseURL(baseUrl);

        var model = NonEmpty(settings?.ModelName)
            ?? NonEmpty(env.GetValueOrDefault("SKYDIVE_MODEL"))
            ?? JsonString(json, "model")
            ?? DefaultModel;

        var key = NonEmpty(settings?.ModelAPIKey)
            ?? NonEmpty(env.GetValueOrDefault("SKYDIVE_API_KEY"))
            ?? JsonString(json, "api_key", "apiKey");

        var timeout = DefaultTimeoutSeconds;
        if (double.TryParse(env.GetValueOrDefault("SKYDIVE_TIMEOUT_SECONDS"), NumberStyles.Float,
                CultureInfo.InvariantCulture, out var envTimeout) && double.IsFinite(envTimeout))
            timeout = envTimeout;
        if (settings is not null && Math.Abs(settings.ModelTimeoutSeconds - DefaultTimeoutSeconds) > 0.001 &&
            double.IsFinite(settings.ModelTimeoutSeconds))
            timeout = settings.ModelTimeoutSeconds;

        var retries = DefaultMaxRetries;
        if (int.TryParse(env.GetValueOrDefault("SKYDIVE_MAX_RETRIES"), out var envRetries))
            retries = envRetries;
        if (settings is not null && settings.ModelMaxRetries != DefaultMaxRetries)
            retries = settings.ModelMaxRetries;

        return new AppConfig
        {
            ApiBase = NormalizedBase(baseUrl),
            Model = model,
            ApiKey = key,
            TimeoutSeconds = Math.Clamp(timeout, 1, 600),
            MaxRetries = Math.Clamp(retries, 0, 5)
        };
    }

    private static Dictionary<string, string> EnvSnapshot()
    {
        var dict = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (System.Collections.DictionaryEntry item in Environment.GetEnvironmentVariables())
            if (item.Key is string key && item.Value is string value) dict[key] = value;
        return dict;
    }

    private static Dictionary<string, JsonElement> LoadJson(string path)
    {
        try
        {
            if (!File.Exists(path)) return new Dictionary<string, JsonElement>();
            using var doc = JsonDocument.Parse(File.ReadAllText(path));
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return new Dictionary<string, JsonElement>();
            return doc.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.Clone());
        }
        catch
        {
            return new Dictionary<string, JsonElement>();
        }
    }

    /// <summary>密钥脱敏：任何日志/异常只显示掩码，绝不输出完整 Key。</summary>
    public static string MaskSecret(string? secret)
    {
        if (string.IsNullOrEmpty(secret)) return "";
        var trimmed = secret.Trim();
        if (trimmed.Length <= 4) return "••••";
        if (trimmed.Length <= 8) return trimmed[..1] + "••••" + trimmed[^1..];
        return trimmed[..3] + "••••••" + trimmed[^3..];
    }

    public static string SanitizeForLog(string? value, string? apiKey = null)
    {
        if (string.IsNullOrEmpty(value)) return "";
        var text = value;
        if (!string.IsNullOrEmpty(apiKey) && apiKey.Length >= 4)
            text = text.Replace(apiKey, "***", StringComparison.Ordinal);
        text = System.Text.RegularExpressions.Regex.Replace(text,
            @"(?i)Bearer\s+[A-Za-z0-9._\-]{8,}", "Bearer ***");
        text = System.Text.RegularExpressions.Regex.Replace(text,
            @"(?i)(api[_-]?key|authorization|token)\s*[:=]\s*[A-Za-z0-9._\-]{8,}", "$1=***");
        return text;
    }
}
