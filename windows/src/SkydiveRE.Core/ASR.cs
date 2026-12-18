using System.Net.Http.Headers;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace SkydiveRE.Core;

public enum ASRConfigError
{
    EmptyBaseURL,
    InvalidBaseURL,
    EmptyWSURL,
    InvalidWSURL,
    EmptyModel,
    EmptyAPIKey,
    InvalidStreamProtocol,
    InvalidTimeout,
    TimeoutOutOfRange
}

public sealed class ASRConfigException : Exception
{
    public ASRConfigError Kind { get; }
    public ASRConfigException(ASRConfigError kind, string detail = "") : base(MessageFor(kind, detail)) => Kind = kind;

    public static string MessageFor(ASRConfigError kind, string detail = "") => kind switch
    {
        ASRConfigError.EmptyBaseURL => "兼容整段转写需要填写 Base URL（例如 http://127.0.0.1:18300）",
        ASRConfigError.InvalidBaseURL => $"ASR Base URL 无效：{detail}；需要 http/https 地址，且不能指向官方端点",
        ASRConfigError.EmptyWSURL => "流式 WebSocket ASR 需要填写 WebSocket 地址（例如 ws://127.0.0.1:18310/v1/streaming-asr）",
        ASRConfigError.InvalidWSURL => $"流式 WebSocket ASR 地址无效：{detail}；需要 ws/wss 地址，且不能指向官方端点",
        ASRConfigError.EmptyModel => "需要填写 ASR 模型名称（本地无模型要求的服务可填任意占位名称，如 your-asr-model）",
        ASRConfigError.EmptyAPIKey => "需要填写 ASR API Key（本地无鉴权服务可填任意占位名称，如 local-key）",
        ASRConfigError.InvalidStreamProtocol => $"流式 ASR 协议参数无效：{detail}",
        ASRConfigError.InvalidTimeout => $"ASR 超时必须是数字（秒）: {detail}",
        ASRConfigError.TimeoutOutOfRange => "ASR 超时必须介于 1–600 秒之间",
        _ => "ASR 配置无效"
    };
}

public static class ASRModeInfo
{
    public static string Title(this ASRMode mode) => mode switch
    {
        ASRMode.Off => "关闭（仅文字输入）",
        ASRMode.SystemSpeech => "Windows 系统语音识别",
        ASRMode.BatchHTTP => "兼容接口整段转写",
        ASRMode.StreamingWS => "流式 WebSocket ASR（可回退整段 HTTP）",
        _ => mode.ToString()
    };

    public static string Detail(this ASRMode mode) => mode switch
    {
        ASRMode.Off => "不启用语音输入；所有功能仍可通过键盘文字输入使用。",
        ASRMode.SystemSpeech => "使用 Windows 公开系统语音识别能力；如果系统未安装中文语音包会给出中文提示，文字输入仍可用。",
        ASRMode.BatchHTTP => "录音结束后通过 POST /v1/audio/transcriptions（multipart）整段转写；可接自建或本地兼容服务。",
        ASRMode.StreamingWS => "录音过程中通过 WebSocket 流式转写；可配置整段 HTTP 兜底，在流式不可达时自动切换。",
        _ => ""
    };
}

public sealed record StreamingASRConfig
{
    public const string DefaultWSURL = "ws://127.0.0.1:18310/v1/streaming-asr";
    public const string DefaultModel = "your-asr-model";
    public const int DefaultSampleRate = 16000;
    public const string DefaultFormat = "pcm_s16le";
    public const int DefaultChannels = 1;
    public const double DefaultTimeoutSeconds = 10;
    public const double DefaultVADSilenceSeconds = 2.5;
    public const double DefaultVADThreshold = 0.015;

    public string WSURL { get; init; } = DefaultWSURL;
    public int SampleRate { get; init; } = DefaultSampleRate;
    public string Format { get; init; } = DefaultFormat;
    public int Channels { get; init; } = DefaultChannels;
    public double TimeoutSeconds { get; init; } = DefaultTimeoutSeconds;
    public double VADSilenceSeconds { get; init; } = DefaultVADSilenceSeconds;
    public double VADThreshold { get; init; } = DefaultVADThreshold;
    public string Model { get; init; } = DefaultModel;

    public Uri ValidatedURL()
    {
        var raw = WSURL.Trim();
        if (!Uri.TryCreate(raw, UriKind.Absolute, out var uri) ||
            (uri.Scheme != "ws" && uri.Scheme != "wss") || string.IsNullOrWhiteSpace(uri.Host))
            throw new ASRConfigException(ASRConfigError.InvalidWSURL, raw);
        var host = uri.Host.ToLowerInvariant();
        if (host.Contains("openai.com", StringComparison.Ordinal) || host.Contains("chatgpt.com", StringComparison.Ordinal))
            throw new ASRConfigException(ASRConfigError.InvalidWSURL, raw);
        var builder = new UriBuilder(uri);
        var query = builder.Query.TrimStart('?');
        var parts = query.Length == 0 ? new List<string>() : query.Split('&').ToList();
        void Ensure(string name, string value)
        {
            if (!parts.Any(p => p.StartsWith(name + "=", StringComparison.Ordinal)))
                parts.Add($"{name}={Uri.EscapeDataString(value)}");
        }
        Ensure("sample_rate", SampleRate.ToString());
        Ensure("format", Format);
        Ensure("channels", Channels.ToString());
        builder.Query = string.Join("&", parts);
        return builder.Uri;
    }

    public string Summary => $"ws={WSURL} model={Model} sample_rate={SampleRate} format={Format} channels={Channels} timeout={(int)TimeoutSeconds}s vad_silence={VADSilenceSeconds}s";
}

public sealed record ASRConfig
{
    public string BaseURL { get; init; } = "";
    public string Model { get; init; } = "";
    public string? APIKey { get; init; }
    public string Language { get; init; } = "zh-CN";
    public double TimeoutSeconds { get; init; } = 15;

    public static string NormalizedBase(string raw)
    {
        var value = raw.Trim().TrimEnd('/');
        if (value.EndsWith("/audio/transcriptions", StringComparison.Ordinal)) value = value[..^"/audio/transcriptions".Length];
        return value;
    }

    public Uri ValidateBaseURL()
    {
        var normalized = NormalizedBase(BaseURL);
        if (!Uri.TryCreate(normalized, UriKind.Absolute, out var uri) ||
            (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps) || string.IsNullOrWhiteSpace(uri.Host))
            throw new ASRConfigException(ASRConfigError.InvalidBaseURL, BaseURL);
        var host = uri.Host.ToLowerInvariant();
        if (host.Contains("openai.com", StringComparison.Ordinal) || host.Contains("chatgpt.com", StringComparison.Ordinal))
            throw new ASRConfigException(ASRConfigError.InvalidBaseURL, BaseURL);
        return uri;
    }

    public Uri TranscriptionURL
    {
        get
        {
            var normalized = NormalizedBase(BaseURL);
            if (!normalized.EndsWith("/v1", StringComparison.Ordinal))
            {
                // 兼容 base 不带 /v1 的写法，但若已带自定义路径则不额外拼接 v1
                var path = Uri.TryCreate(normalized, UriKind.Absolute, out var u) ? u.AbsolutePath.Trim('/') : "";
                if (path.Length == 0) normalized += "/v1";
                else normalized += "/v1";
            }
            return new Uri(normalized + "/audio/transcriptions");
        }
    }

    public string RedactedSummary => $"base={NormalizedBase(BaseURL)} model={Model} key={(string.IsNullOrEmpty(APIKey) ? "未配置" : "已配置（已隐藏）")} lang={Language} timeout={(int)TimeoutSeconds}s";
}

public sealed record ASRConfigDraft
{
    public ASRMode Mode { get; init; } = ASRMode.Off;
    public string BaseURL { get; init; } = "";
    public string WSURL { get; init; } = "";
    public string Model { get; init; } = "";
    public string APIKey { get; init; } = "";
    public string Language { get; init; } = "zh-CN";
    public double TimeoutSeconds { get; init; } = 15;
    public bool FallbackEnabled { get; init; } = true;
    public bool ClearStoredKey { get; init; }
    public bool HasExistingKey { get; init; }
    public int StreamSampleRate { get; init; } = 16000;
    public string StreamFormat { get; init; } = "pcm_s16le";
    public int StreamChannels { get; init; } = 1;

    public ASRConfigDraft Validated()
    {
        var lang = Language.Trim();
        if (lang.Length == 0) lang = "zh-CN";
        if (!double.IsFinite(TimeoutSeconds) || TimeoutSeconds < 1 || TimeoutSeconds > 600)
            throw new ASRConfigException(ASRConfigError.TimeoutOutOfRange);
        if (StreamSampleRate is < 8000 or > 48000 || StreamChannels is < 1 or > 2 ||
            string.IsNullOrWhiteSpace(StreamFormat))
            throw new ASRConfigException(ASRConfigError.InvalidStreamProtocol, "采样率 8000–48000、声道 1–2、格式非空");
        if (ClearStoredKey && !string.IsNullOrWhiteSpace(APIKey))
            throw new ASRConfigException(ASRConfigError.EmptyAPIKey, "已勾选清除保存的 ASR Key，请先取消勾选再输入新 Key");

        var baseTrim = BaseURL.Trim();
        var wsTrim = WSURL.Trim();
        var modelTrim = Model.Trim();
        var keyTrim = APIKey.Trim();
        switch (Mode)
        {
            case ASRMode.BatchHTTP:
                if (baseTrim.Length == 0) throw new ASRConfigException(ASRConfigError.EmptyBaseURL);
                new ASRConfig { BaseURL = baseTrim, Model = modelTrim, APIKey = keyTrim, Language = lang, TimeoutSeconds = TimeoutSeconds }.ValidateBaseURL();
                if (modelTrim.Length == 0) throw new ASRConfigException(ASRConfigError.EmptyModel);
                if (keyTrim.Length == 0 && !HasExistingKey && !ClearStoredKey)
                    throw new ASRConfigException(ASRConfigError.EmptyAPIKey);
                break;
            case ASRMode.StreamingWS:
                if (wsTrim.Length == 0) throw new ASRConfigException(ASRConfigError.EmptyWSURL);
                new StreamingASRConfig { WSURL = wsTrim, SampleRate = StreamSampleRate, Format = StreamFormat, Channels = StreamChannels, TimeoutSeconds = TimeoutSeconds, Model = modelTrim.Length == 0 ? "your-asr-model" : modelTrim }.ValidatedURL();
                if (FallbackEnabled)
                {
                    if (baseTrim.Length == 0) throw new ASRConfigException(ASRConfigError.EmptyBaseURL);
                    new ASRConfig { BaseURL = baseTrim }.ValidateBaseURL();
                }
                break;
            case ASRMode.SystemSpeech:
            case ASRMode.Off:
                break;
        }
        return this with
        {
            BaseURL = baseTrim,
            WSURL = wsTrim,
            Model = modelTrim,
            Language = lang,
            APIKey = keyTrim
        };
    }

    public static void Apply(SkydiveRESettings settings, ASRConfigDraft draft)
    {
        var valid = draft.Validated();
        settings.ASRMode = valid.Mode;
        settings.ASRBaseURL = valid.BaseURL;
        settings.ASRWSURL = valid.WSURL;
        settings.ASRModel = valid.Model;
        settings.ASRLanguage = valid.Language;
        settings.ASRTimeoutSeconds = valid.TimeoutSeconds;
        settings.ASRFallbackEnabled = valid.FallbackEnabled;
        settings.ASRSampleRate = valid.StreamSampleRate;
        settings.ASRFormat = valid.StreamFormat;
        settings.ASRChannels = valid.StreamChannels;
        if (valid.ClearStoredKey) settings.ASRAPIKey = "";
        else if (!string.IsNullOrEmpty(valid.APIKey)) settings.ASRAPIKey = valid.APIKey;
    }
}

public sealed record ASRResult(string Text, double? Duration = null, double? Elapsed = null, double? RTF = null, string? Model = null);

public enum WAVParseKind { PCM, Float32 }

public static class WAVBuilder
{
    public static byte[] Header(int sampleRate, int channels, int bitsPerSample, int dataBytes) =>
        Header(sampleRate, channels, bitsPerSample, dataBytes, audioFormat: 1);

    public static byte[] Header(int sampleRate, int channels, int bitsPerSample, int dataBytes, int audioFormat)
    {
        using var ms = new MemoryStream();
        using var w = new BinaryWriter(ms, Encoding.ASCII, leaveOpen: true);
        w.Write(Encoding.ASCII.GetBytes("RIFF"));
        w.Write((uint)(36 + dataBytes));
        w.Write(Encoding.ASCII.GetBytes("WAVE"));
        w.Write(Encoding.ASCII.GetBytes("fmt "));
        w.Write((uint)16);
        w.Write((ushort)audioFormat);
        w.Write((ushort)Math.Max(1, channels));
        w.Write((uint)Math.Max(1, sampleRate));
        var blockAlign = (ushort)(Math.Max(1, channels) * Math.Max(1, bitsPerSample) / 8);
        w.Write((uint)(Math.Max(1, sampleRate) * blockAlign));
        w.Write(blockAlign);
        w.Write((ushort)Math.Max(1, bitsPerSample));
        w.Write(Encoding.ASCII.GetBytes("data"));
        w.Write((uint)dataBytes);
        return ms.ToArray();
    }

    public static byte[] Wav(byte[] pcm, int sampleRate = 16000, int channels = 1, int bitsPerSample = 16)
    {
        var header = Header(sampleRate, channels, bitsPerSample, pcm.Length);
        var output = new byte[header.Length + pcm.Length];
        Buffer.BlockCopy(header, 0, output, 0, header.Length);
        Buffer.BlockCopy(pcm, 0, output, header.Length, pcm.Length);
        return output;
    }

    public static byte[] WavFloat32(byte[] pcmFloat32, int sampleRate = 16000, int channels = 1)
    {
        var header = Header(sampleRate, channels, 32, pcmFloat32.Length, audioFormat: 3);
        var output = new byte[header.Length + pcmFloat32.Length];
        Buffer.BlockCopy(header, 0, output, 0, header.Length);
        Buffer.BlockCopy(pcmFloat32, 0, output, header.Length, pcmFloat32.Length);
        return output;
    }

    public static byte[] Wav16kMono(byte[] pcm) => Wav(pcm, 16000, 1, 16);

    public static (byte[] Pcm, int SampleRate, int Channels, int BitsPerSample, WAVParseKind Kind)? ParsePcm(byte[] wavData)
    {
        if (wavData.Length < 44) return null;
        if (wavData[0] != 'R' || wavData[1] != 'I' || wavData[2] != 'F' || wavData[3] != 'F') return null;
        if (wavData[8] != 'W' || wavData[9] != 'A' || wavData[10] != 'V' || wavData[11] != 'E') return null;
        var pos = 12;
        int sampleRate = 0, channels = 0, bits = 0, format = 0;
        byte[]? pcm = null;
        while (pos + 8 <= wavData.Length)
        {
            var id = Encoding.ASCII.GetString(wavData, pos, 4);
            var size = BitConverter.ToInt32(wavData, pos + 4);
            pos += 8;
            if (size < 0 || pos + size > wavData.Length)
            {
                if (id == "data")
                {
                    var available = Math.Max(0, wavData.Length - pos);
                    pcm = wavData[pos..(pos + available)];
                    break;
                }
                return null;
            }
            if (id == "fmt ")
            {
                if (size < 16) return null;
                format = BitConverter.ToUInt16(wavData, pos);
                channels = BitConverter.ToUInt16(wavData, pos + 2);
                sampleRate = BitConverter.ToInt32(wavData, pos + 4);
                bits = BitConverter.ToUInt16(wavData, pos + 14);
                if (format == 0xFFFE && size >= 40) format = BitConverter.ToUInt16(wavData, pos + 24);
            }
            else if (id == "data")
            {
                pcm = wavData[pos..(pos + size)];
            }
            pos += size + (size % 2);
        }
        if (pcm is null || sampleRate <= 0 || channels <= 0 || bits <= 0) return null;
        var kind = format == 3 && bits == 32 ? WAVParseKind.Float32 : WAVParseKind.PCM;
        return (pcm, sampleRate, channels, bits, kind);
    }

    public static IReadOnlyList<byte[]> SliceWav(byte[] wavData, double chunkSeconds)
    {
        var parsed = ParsePcm(wavData);
        if (parsed is null) return Array.Empty<byte[]>();
        var (pcm, sr, ch, bits, _) = parsed.Value;
        var bytesPerFrame = Math.Max(1, ch * Math.Max(1, bits) / 8);
        var bytesPerSecond = sr * bytesPerFrame;
        var chunkBytes = (int)Math.Max(bytesPerFrame, Math.Round(bytesPerSecond * Math.Max(0.1, chunkSeconds)));
        chunkBytes -= chunkBytes % bytesPerFrame;
        if (chunkBytes <= 0) chunkBytes = bytesPerFrame;
        var chunks = new List<byte[]>();
        for (var offset = 0; offset < pcm.Length; offset += chunkBytes)
        {
            var len = Math.Min(chunkBytes, pcm.Length - offset);
            if (len <= 0) break;
            var slice = new byte[len];
            Buffer.BlockCopy(pcm, offset, slice, 0, len);
            chunks.Add(Wav(slice, sr, ch, bits));
        }
        return chunks;
    }
}

public sealed class ASRClient
{
    private readonly ASRConfig _config;
    private readonly HttpClient _http;

    public ASRClient(ASRConfig config, HttpClient? http = null)
    {
        _config = config;
        _http = http ?? new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
    }

    public static HttpRequestMessage BuildTranscriptionRequest(ASRConfig config, byte[] wavData, string filename = "audio.wav")
    {
        config.ValidateBaseURL();
        if (wavData.Length == 0) throw new InvalidOperationException("没有可转写的音频数据");
        var boundary = "----SkydiveREBoundary" + Guid.NewGuid().ToString("N");
        var body = new MemoryStream();
        void Append(string s) { var b = Encoding.UTF8.GetBytes(s); body.Write(b, 0, b.Length); }
        Append($"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{filename}\"\r\nContent-Type: audio/wav\r\n\r\n");
        body.Write(wavData, 0, wavData.Length);
        Append("\r\n");
        Append($"--{boundary}\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n{config.Model}\r\n");
        if (!string.IsNullOrWhiteSpace(config.Language))
            Append($"--{boundary}\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\n{config.Language.Trim()}\r\n");
        Append($"--{boundary}--\r\n");
        var request = new HttpRequestMessage(HttpMethod.Post, config.TranscriptionURL);
        request.Content = new ByteArrayContent(body.ToArray());
        request.Content.Headers.ContentType = MediaTypeHeaderValue.Parse($"multipart/form-data; boundary={boundary}");
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (!string.IsNullOrEmpty(config.APIKey))
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", config.APIKey);
        return request;
    }

    public static ASRResult ParseTranscriptionResponse(byte[] data)
    {
        try
        {
            using var doc = JsonDocument.Parse(data);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) throw new InvalidOperationException("响应不是 JSON 对象");
            if (root.TryGetProperty("error", out var err))
            {
                var msg = err.ValueKind == JsonValueKind.Object && err.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String
                    ? m.GetString() ?? err.ToString()
                    : err.ToString();
                throw new InvalidOperationException($"API error: {msg}");
            }
            if (!root.TryGetProperty("text", out var text) || text.ValueKind != JsonValueKind.String)
                throw new InvalidOperationException("缺少 text 字段");
            return new ASRResult(
                (text.GetString() ?? "").Trim(),
                root.TryGetProperty("duration", out var d) && d.TryGetDouble(out var dv) ? dv : null,
                root.TryGetProperty("elapsed", out var e) && e.TryGetDouble(out var ev) ? ev : null,
                root.TryGetProperty("rtf", out var r) && r.TryGetDouble(out var rv) ? rv : null,
                root.TryGetProperty("model", out var mo) && mo.ValueKind == JsonValueKind.String ? mo.GetString() : null);
        }
        catch (JsonException ex)
        {
            throw new InvalidOperationException($"响应不是 JSON 对象: {ex.Message}");
        }
    }

    public async Task<ASRResult> TranscribeAsync(byte[] wavData, CancellationToken ct = default)
    {
        using var request = BuildTranscriptionRequest(_config, wavData);
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(Math.Clamp(_config.TimeoutSeconds, 1, 600)));
        try
        {
            using var response = await _http.SendAsync(request, cts.Token).ConfigureAwait(false);
            var bytes = await response.Content.ReadAsByteArrayAsync(cts.Token).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
            {
                var body = AppConfig.SanitizeForLog(Encoding.UTF8.GetString(bytes), _config.APIKey);
                if (body.Length > 400) body = body[..400] + "...";
                throw new InvalidOperationException($"ASR 返回 HTTP {(int)response.StatusCode}: {body}");
            }
            return ParseTranscriptionResponse(bytes);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new TimeoutException($"ASR 请求超时（{(int)_config.TimeoutSeconds}s），服务 {ASRConfig.NormalizedBase(_config.BaseURL)} 可能过慢或不可达；已降级为文字输入。");
        }
    }
}

public enum StreamingASREventKind { Ready, Partial, Final, Error, Unknown }
public sealed record StreamingASREvent(StreamingASREventKind Kind, string? Text = null, int? Seq = null, string? Model = null, string? Message = null, string? UnknownType = null);

public static class StreamingASRProtocol
{
    public const string EndMessage = "{\"type\":\"end\"}";
    public const string ResetMessage = "{\"type\":\"reset\"}";

    public static string AudioMessage(byte[] pcm)
    {
        var obj = new Dictionary<string, object?> { ["type"] = "audio", ["pcm"] = Convert.ToBase64String(pcm) };
        return JsonSerializer.Serialize(obj);
    }

    public static StreamingASREvent ParseServerMessage(string text)
    {
        try
        {
            using var doc = JsonDocument.Parse(text);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new StreamingASREvent(StreamingASREventKind.Unknown, UnknownType: "invalid_json");
            var type = root.TryGetProperty("type", out var t) && t.ValueKind == JsonValueKind.String ? (t.GetString() ?? "unknown").ToLowerInvariant() : "unknown";
            int? seq = root.TryGetProperty("seq", out var s) && s.TryGetInt32(out var sv) ? sv : null;
            string? Str(string name) => root.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.String ? el.GetString() : null;
            return type switch
            {
                "ready" => new StreamingASREvent(StreamingASREventKind.Ready, Model: Str("model")),
                "partial" => new StreamingASREvent(StreamingASREventKind.Partial, Str("text") ?? "", seq),
                "final" => new StreamingASREvent(StreamingASREventKind.Final, Str("text") ?? "", seq),
                "error" => new StreamingASREvent(StreamingASREventKind.Error, Message: Str("message") ?? "未知服务端错误"),
                _ => new StreamingASREvent(StreamingASREventKind.Unknown, UnknownType: type)
            };
        }
        catch
        {
            return new StreamingASREvent(StreamingASREventKind.Unknown, UnknownType: "invalid_json");
        }
    }
}

public sealed class StreamingASRSession : IAsyncDisposable
{
    private readonly ClientWebSocket _socket = new();
    private readonly StreamingASRConfig _config;
    private readonly SemaphoreSlim _sendLock = new(1, 1);
    private bool _closed;

    public StreamingASRSession(StreamingASRConfig config) => _config = config;

    public async Task ConnectAsync(CancellationToken ct = default)
    {
        var url = _config.ValidatedURL();
        _socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(_config.TimeoutSeconds));
        try
        {
            await _socket.ConnectAsync(url, cts.Token).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !ct.IsCancellationRequested)
        {
            throw new InvalidOperationException($"流式 ASR 连接失败（{url}）：{AppConfig.SanitizeForLog(ex.Message)}");
        }
    }

    public async Task SendAsync(string text, CancellationToken ct = default)
    {
        await _sendLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_socket.State != WebSocketState.Open) throw new InvalidOperationException("流式 ASR 连接已关闭");
            var bytes = Encoding.UTF8.GetBytes(text);
            await _socket.SendAsync(bytes, WebSocketMessageType.Text, true, ct).ConfigureAwait(false);
        }
        finally { _sendLock.Release(); }
    }

    public Task SendAudioAsync(byte[] pcm, CancellationToken ct = default) => SendAsync(StreamingASRProtocol.AudioMessage(pcm), ct);
    public Task SendEndAsync(CancellationToken ct = default) => SendAsync(StreamingASRProtocol.EndMessage, ct);
    public Task SendResetAsync(CancellationToken ct = default) => SendAsync(StreamingASRProtocol.ResetMessage, ct);

    public async Task<StreamingASREvent?> ReceiveEventAsync(CancellationToken ct = default)
    {
        var buffer = new byte[8192];
        using var ms = new MemoryStream();
        while (true)
        {
            var result = await _socket.ReceiveAsync(buffer.AsMemory(), ct).ConfigureAwait(false);
            if (result.MessageType == WebSocketMessageType.Close) return null;
            ms.Write(buffer, 0, result.Count);
            if (result.EndOfMessage) break;
            if (ms.Length > 1024 * 1024) throw new InvalidOperationException("流式 ASR 服务端消息过长");
        }
        return StreamingASRProtocol.ParseServerMessage(Encoding.UTF8.GetString(ms.ToArray()));
    }

    public void Close()
    {
        if (_closed) return;
        _closed = true;
        try
        {
            if (_socket.State == WebSocketState.Open)
                _socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "done", CancellationToken.None).GetAwaiter().GetResult();
        }
        catch { }
        _socket.Dispose();
    }

    public async ValueTask DisposeAsync()
    {
        if (_closed) return;
        _closed = true;
        try
        {
            if (_socket.State is WebSocketState.Open or WebSocketState.CloseReceived)
                await _socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "done", CancellationToken.None).ConfigureAwait(false);
        }
        catch { }
        _socket.Dispose();
    }
}

public static class TranscriptMerger
{
    public static string MergePartial(string existing, string @new)
    {
        var a = existing.Trim();
        var b = @new.Trim();
        if (b.Length == 0) return a;
        if (a.Length == 0) return b;
        if (b == a) return a;
        if (b.StartsWith(a, StringComparison.Ordinal)) return b;
        if (a.StartsWith(b, StringComparison.Ordinal)) return a;
        var common = 0;
        while (common < Math.Min(a.Length, b.Length) && a[common] == b[common]) common++;
        if (common >= 2 && (double)common / Math.Max(a.Length, b.Length) >= 0.5) return b;
        return Merge(a, b);
    }

    public static string Merge(string existing, string @new)
    {
        var a = existing.Trim();
        var b = @new.Trim();
        if (b.Length == 0) return a;
        if (a.Length == 0) return b;
        if (b == a || a.EndsWith(b, StringComparison.Ordinal)) return a;
        if (b.StartsWith(a, StringComparison.Ordinal)) return b;
        var maxOverlap = Math.Min(12, Math.Min(a.Length, b.Length));
        for (var overlap = maxOverlap; overlap >= 1; overlap--)
            if (a[^overlap..] == b[..overlap])
                return a + b[overlap..];
        var needsSpace = a[^1] < 128 && b[0] < 128;
        return a + (needsSpace ? " " : "") + b;
    }
}

public struct StreamingVADState
{
    public double Threshold { get; }
    public double SilenceDuration { get; }
    public bool HasSpeech { get; private set; }
    public double SilenceSeconds { get; private set; }

    public StreamingVADState(double threshold = StreamingASRConfig.DefaultVADThreshold,
        double silenceDuration = StreamingASRConfig.DefaultVADSilenceSeconds)
    {
        Threshold = threshold;
        SilenceDuration = Math.Max(0, silenceDuration);
        HasSpeech = false;
        SilenceSeconds = 0;
    }

    public bool Enabled => SilenceDuration > 0;

    public bool Ingest(double rms, double chunkDuration)
    {
        if (!Enabled) return false;
        if (rms >= Threshold) { HasSpeech = true; SilenceSeconds = 0; return false; }
        if (!HasSpeech) return false;
        SilenceSeconds += Math.Max(0, chunkDuration);
        return SilenceSeconds >= SilenceDuration;
    }

    public void Reset() { HasSpeech = false; SilenceSeconds = 0; }
}

public static class PCMEnergy
{
    public static double RmsNormalized(byte[] pcm)
    {
        var sampleCount = pcm.Length / 2;
        if (sampleCount == 0) return 0;
        var sumSquares = 0.0;
        for (var i = 0; i < sampleCount; i++)
        {
            var sample = (short)(pcm[i * 2] | (pcm[i * 2 + 1] << 8));
            var normalized = sample / 32768.0;
            sumSquares += normalized * normalized;
        }
        return Math.Sqrt(sumSquares / sampleCount);
    }
}
