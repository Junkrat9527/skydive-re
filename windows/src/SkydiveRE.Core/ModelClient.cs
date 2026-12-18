using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace SkydiveRE.Core;

public enum ModelErrorKind
{
    MissingAPIKey,
    InvalidURL,
    EncodeRequestFailed,
    Transport,
    HttpError,
    InvalidResponse,
    EmptyContent,
    Cancelled,
    ActionParse
}

public sealed class ModelException : Exception
{
    public ModelErrorKind Kind { get; }
    public int? HttpStatus { get; }
    public string? Body { get; }

    public ModelException(ModelErrorKind kind, string message, int? httpStatus = null, string? body = null)
        : base(message)
    {
        Kind = kind;
        HttpStatus = httpStatus;
        Body = body;
    }
}

public sealed record ModelReply(string Content, IReadOnlyList<Action> Actions, TimeSpan Elapsed, int HttpStatus);

public sealed record ModelStreamReply(string Content, string? FinishReason, int ReasoningCharacters, TimeSpan Elapsed, int HttpStatus)
{
    public bool Truncated => FinishReason is "length" or "content_filter";
}

public enum ModelRequestEventKind { AttemptStarted, Retrying }

public sealed record ModelRequestEvent(ModelRequestEventKind Kind, int Attempt, int MaxAttempts, string? Reason = null, int DelayMs = 0);

public sealed record ModelConnectionTestResult(bool Ok, int StatusCode, IReadOnlyList<string> Models, string Message, TimeSpan Elapsed);

public sealed class ModelClient
{
    private readonly AppConfig _config;
    private readonly HttpClient _http;

    public ModelClient(AppConfig config, HttpClient? http = null)
    {
        _config = config;
        _http = http ?? CreateHttpClient(config);
    }

    private static HttpClient CreateHttpClient(AppConfig config)
    {
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            ConnectTimeout = TimeSpan.FromSeconds(Math.Min(20, config.TimeoutSeconds))
        };
        return new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
    }

    public static string ParseChatCompletionContent(byte[] data)
    {
        try
        {
            using var doc = JsonDocument.Parse(data);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) throw new ModelException(ModelErrorKind.InvalidResponse, "API 响应格式异常: 响应不是 JSON 对象");
            if (root.TryGetProperty("error", out var err))
            {
                var msg = err.ValueKind == JsonValueKind.Object && err.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String
                    ? m.GetString() ?? err.ToString()
                    : err.ToString();
                throw new ModelException(ModelErrorKind.InvalidResponse, $"API 响应格式异常: API error: {msg}");
            }
            if (!root.TryGetProperty("choices", out var choices) || choices.ValueKind != JsonValueKind.Array || choices.GetArrayLength() == 0)
                throw new ModelException(ModelErrorKind.InvalidResponse, "API 响应格式异常: 缺少 choices");
            var first = choices[0];
            var finishReason = first.TryGetProperty("finish_reason", out var fr) && fr.ValueKind == JsonValueKind.String ? fr.GetString()?.Trim() : null;
            if (!first.TryGetProperty("message", out var message) || message.ValueKind != JsonValueKind.Object)
                throw new ModelException(ModelErrorKind.InvalidResponse, "API 响应格式异常: 缺少 message");
            var contentText = ExtractContentText(message);
            if (contentText is not null)
            {
                if (string.IsNullOrWhiteSpace(contentText)) throw new ModelException(ModelErrorKind.EmptyContent, "API 返回的 content 为空");
                return contentText;
            }
            if (first.TryGetProperty("text", out var legacy) && legacy.ValueKind == JsonValueKind.String)
            {
                var text = legacy.GetString() ?? "";
                if (string.IsNullOrWhiteSpace(text)) throw new ModelException(ModelErrorKind.EmptyContent, "API 返回的 content 为空");
                return text;
            }
            var reason = string.IsNullOrEmpty(finishReason) ? "未知" : finishReason;
            if (!message.TryGetProperty("content", out var c) || c.ValueKind == JsonValueKind.Null)
            {
                var detail = $"content 为空（finish_reason={reason}）";
                if (TryExtractString(message, out var reasoning, "reasoning_content", "reasoning") && !string.IsNullOrWhiteSpace(reasoning))
                    detail += "，模型返回了 reasoning 但没有最终内容，可能被 max_tokens 截断";
                throw new ModelException(ModelErrorKind.InvalidResponse, "API 响应格式异常: " + detail);
            }
            throw new ModelException(ModelErrorKind.InvalidResponse, $"API 响应格式异常: content 类型不支持（{c.ValueKind}，finish_reason={reason}）");
        }
        catch (JsonException ex)
        {
            throw new ModelException(ModelErrorKind.InvalidResponse, $"API 响应格式异常: {ex.Message}");
        }
    }

    private static string? ExtractContentText(JsonElement container)
    {
        if (!container.TryGetProperty("content", out var content)) return null;
        if (content.ValueKind == JsonValueKind.String) return content.GetString();
        if (content.ValueKind != JsonValueKind.Array) return null;
        var sb = new StringBuilder();
        foreach (var part in content.EnumerateArray())
        {
            if (part.ValueKind == JsonValueKind.String) { sb.Append(part.GetString()); continue; }
            if (part.ValueKind == JsonValueKind.Object)
            {
                if (part.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String) { sb.Append(t.GetString()); continue; }
                if (part.TryGetProperty("content", out var nested) && nested.ValueKind == JsonValueKind.String) sb.Append(nested.GetString());
            }
        }
        return sb.Length > 0 ? sb.ToString() : "";
    }

    private static bool TryExtractString(JsonElement obj, out string value, params string[] names)
    {
        foreach (var name in names)
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.String)
            {
                value = el.GetString() ?? "";
                return true;
            }
        value = "";
        return false;
    }

    public static HttpRequestMessage BuildChatRequest(AppConfig config, PromptBuildOptions options, string apiKey, out string bodyJson)
    {
        var url = config.ChatCompletionsURL ?? throw new ModelException(ModelErrorKind.InvalidURL, "API URL 无效");
        bodyJson = JsonSerializer.Serialize(PromptBuilder.BuildChatBody(config, options));
        var request = new HttpRequestMessage(HttpMethod.Post, url);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (!string.IsNullOrEmpty(apiKey))
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        request.Content = new StringContent(bodyJson, Encoding.UTF8, "application/json");
        return request;
    }

    public async Task<ModelConnectionTestResult> TestConnectionAsync(CancellationToken ct = default)
    {
        var started = Stopwatch.StartNew();
        var url = _config.ModelsURL;
        if (url is null) return new ModelConnectionTestResult(false, 0, Array.Empty<string>(), "接口地址无效", started.Elapsed);
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
            if (!string.IsNullOrEmpty(_config.ApiKey))
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _config.ApiKey);
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromSeconds(_config.TimeoutSeconds));
            using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cts.Token).ConfigureAwait(false);
            var status = (int)response.StatusCode;
            var text = await response.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
            if (status is < 200 or >= 300)
            {
                var safeBody = AppConfig.SanitizeForLog(text, _config.ApiKey);
                if (safeBody.Length > 300) safeBody = safeBody[..300];
                return new ModelConnectionTestResult(false, status, Array.Empty<string>(), $"HTTP {status}: {safeBody}", started.Elapsed);
            }
            var models = new List<string>();
            try
            {
                using var doc = JsonDocument.Parse(text);
                if (doc.RootElement.TryGetProperty("data", out var data) && data.ValueKind == JsonValueKind.Array)
                    foreach (var item in data.EnumerateArray())
                    {
                        if (item.TryGetProperty("id", out var id) && id.ValueKind == JsonValueKind.String)
                        {
                            var value = id.GetString();
                            if (!string.IsNullOrEmpty(value)) models.Add(value);
                        }
                    }
            }
            catch { }
            return new ModelConnectionTestResult(true, status, models, models.Count > 0 ? $"连接成功，发现 {models.Count} 个模型" : "连接成功", started.Elapsed);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return new ModelConnectionTestResult(false, 0, Array.Empty<string>(), "连接超时", started.Elapsed);
        }
        catch (Exception ex)
        {
            return new ModelConnectionTestResult(false, 0, Array.Empty<string>(), $"网络请求失败: {AppConfig.SanitizeForLog(ex.Message, _config.ApiKey)}", started.Elapsed);
        }
    }

    /// <summary>非流式请求（兼容模式）。</summary>
    public async Task<ModelReply> SendAsync(PromptBuildOptions options, Action<ModelRequestEvent>? onEvent = null, CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(_config.ApiKey))
            throw new ModelException(ModelErrorKind.MissingAPIKey, "未配置 API Key：请在 设置 → 模型配置 填写");
        var started = Stopwatch.StartNew();
        var maxAttempts = _config.MaxRetries + 1;
        ModelException? lastError = null;
        for (var attempt = 0; attempt < maxAttempts; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            if (attempt > 0)
                await Task.Delay(500 * (1 << (attempt - 1)), ct).ConfigureAwait(false);
            onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.AttemptStarted, attempt + 1, maxAttempts));
            try
            {
                using var request = BuildChatRequest(_config, options with { Stream = false }, _config.ApiKey, out _);
                using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                cts.CancelAfter(TimeSpan.FromSeconds(_config.TimeoutSeconds));
                using var response = await _http.SendAsync(request, cts.Token).ConfigureAwait(false);
                var status = (int)response.StatusCode;
                var bytes = await response.Content.ReadAsByteArrayAsync(cts.Token).ConfigureAwait(false);
                if (status is < 200 or >= 300)
                {
                    var body = AppConfig.SanitizeForLog(Encoding.UTF8.GetString(bytes), _config.ApiKey);
                    if (body.Length > 600) body = body[..600] + "...";
                    var err = new ModelException(ModelErrorKind.HttpError, $"API 返回 HTTP {status}: {body}", status, body);
                    if ((status == 429 || status >= 500) && attempt < _config.MaxRetries)
                    {
                        lastError = err;
                        onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, $"HTTP {status}", 500 * (1 << attempt)));
                        continue;
                    }
                    throw err;
                }
                var content = ParseChatCompletionContent(bytes);
                var actions = ParseActionsOrThrow(content);
                return new ModelReply(content, actions, started.Elapsed, status);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw new ModelException(ModelErrorKind.Cancelled, "模型请求已取消（任务已停止）");
            }
            catch (OperationCanceledException)
            {
                lastError = new ModelException(ModelErrorKind.Transport, "模型请求超时");
                if (attempt < _config.MaxRetries)
                {
                    onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, "超时", 500 * (1 << attempt)));
                    continue;
                }
                throw lastError;
            }
            catch (ModelException) { throw; }
            catch (Exception ex)
            {
                var msg = AppConfig.SanitizeForLog(ex.Message, _config.ApiKey);
                lastError = new ModelException(ModelErrorKind.Transport, $"网络请求失败: {msg}");
                if (attempt < _config.MaxRetries)
                {
                    onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, msg, 500 * (1 << attempt)));
                    continue;
                }
                throw lastError;
            }
        }
        throw lastError ?? new ModelException(ModelErrorKind.Transport, "未知错误");
    }

    public static IReadOnlyList<Action> ParseActionsOrThrow(string content)
    {
        try
        {
            var trimmed = content.Trim();
            if (trimmed.StartsWith('{') || trimmed.StartsWith('['))
            {
                var actions = ActionParser.Parse(trimmed);
                if (actions.Count > 0) return actions;
            }
            var parser = new StreamingCommandParser();
            var events = parser.Consume(content);
            events = events.Concat(parser.Finish()).ToList();
            var list = new List<Action>();
            foreach (var ev in events)
            {
                if (ev.Kind == CommandEventKind.ParseError)
                    throw new ModelException(ModelErrorKind.ActionParse, ev.Error ?? "动作解析失败");
                if (ev.Action is not null) list.Add(ev.Action);
            }
            if (list.Count == 0) throw new ModelException(ModelErrorKind.EmptyContent, "API 返回的 content 为空");
            return list;
        }
        catch (ModelException) { throw; }
        catch (ActionParseException ex)
        {
            throw new ModelException(ModelErrorKind.ActionParse, ex.Message);
        }
    }

    /// <summary>
    /// 流式 SSE 请求：按原始字节读取，保留空行/CRLF；回调 content delta。
    /// 已收到任意 content/reasoning delta 后绝不重试，避免重复执行命令。
    /// </summary>
    public async Task<ModelStreamReply> StreamAsync(
        PromptBuildOptions options,
        Action<string>? onContentDelta = null,
        Action<ModelRequestEvent>? onEvent = null,
        CancellationToken ct = default,
        Func<Action, string, Task>? onAction = null)
    {
        var commandParser = onAction is not null ? new StreamingCommandParser() : null;
        string? parserError = null;
        async Task DrainAsync(IReadOnlyList<CommandStreamEvent> events)
        {
            foreach (var ev in events)
            {
                if (ev.Kind == CommandEventKind.ParseError)
                {
                    parserError ??= ev.Error ?? "动作解析失败";
                    continue;
                }
                if (ev.Action is not null && onAction is not null)
                    await onAction(ev.Action, ev.RawLine ?? "").ConfigureAwait(false);
            }
        }
        if (string.IsNullOrEmpty(_config.ApiKey))
            throw new ModelException(ModelErrorKind.MissingAPIKey, "未配置 API Key：请在 设置 → 模型配置 填写");
        var started = Stopwatch.StartNew();
        var maxAttempts = _config.MaxRetries + 1;
        ModelException? lastError = null;
        for (var attempt = 0; attempt < maxAttempts; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            if (attempt > 0) await Task.Delay(500 * (1 << (attempt - 1)), ct).ConfigureAwait(false);
            onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.AttemptStarted, attempt + 1, maxAttempts));
            var hadDelta = false;
            try
            {
                using var request = BuildChatRequest(_config, options with { Stream = true }, _config.ApiKey, out _);
                using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                cts.CancelAfter(TimeSpan.FromSeconds(_config.TimeoutSeconds + 10));
                using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cts.Token).ConfigureAwait(false);
                var status = (int)response.StatusCode;
                if (status is < 200 or >= 300)
                {
                    var bodyBytes = await response.Content.ReadAsByteArrayAsync(cts.Token).ConfigureAwait(false);
                    var body = AppConfig.SanitizeForLog(Encoding.UTF8.GetString(bodyBytes), _config.ApiKey);
                    if (body.Length > 600) body = body[..600] + "...";
                    var err = new ModelException(ModelErrorKind.HttpError, $"API 返回 HTTP {status}: {body}", status, body);
                    if ((status == 429 || status >= 500) && attempt < _config.MaxRetries)
                    {
                        lastError = err;
                        onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, $"HTTP {status}", 500 * (1 << attempt)));
                        continue;
                    }
                    throw err;
                }
                await using var stream = await response.Content.ReadAsStreamAsync(cts.Token).ConfigureAwait(false);
                var sse = new SSEParser();
                var content = new StringBuilder();
                var reasoningChars = 0;
                string? finishReason = null;
                var sawSseData = false;
                var raw = new MemoryStream();
                var buffer = new byte[4096];
                var done = false;
                while (!done)
                {
                    var read = await stream.ReadAsync(buffer.AsMemory(0, buffer.Length), cts.Token).ConfigureAwait(false);
                    if (read <= 0) break;
                    var chunk = new byte[read];
                    Buffer.BlockCopy(buffer, 0, chunk, 0, read);
                    raw.Write(chunk, 0, read);
                    if (raw.Length > 4 * 1024 * 1024) raw.SetLength(0);
                    var events = sse.Feed(chunk);
                    foreach (var ev in events)
                    {
                        if (ev.Kind == SSEEventKind.Done) { done = true; break; }
                        if (ev.Kind == SSEEventKind.Data && ev.Data is not null)
                        {
                            sawSseData = true;
                            var parsedEvents = new List<CommandStreamEvent>();
                            ProcessSsePayload(ev.Data, content, ref reasoningChars, ref finishReason, piece =>
                            {
                                hadDelta = true;
                                onContentDelta?.Invoke(piece);
                                if (commandParser is not null)
                                    parsedEvents.AddRange(commandParser.Consume(piece));
                            });
                            if (parsedEvents.Count > 0) await DrainAsync(parsedEvents).ConfigureAwait(false);
                        }
                    }
                }
                if (!done) sse.Finish();
                if (commandParser is not null)
                {
                    if (content.Length == 0)
                    {
                        // 网关忽略 stream，返回普通 JSON：走单步解析
                    }
                    else
                    {
                        var finalEvents = commandParser.Finish(finishReason is "length" or "content_filter");
                        await DrainAsync(finalEvents).ConfigureAwait(false);
                    }
                }

                // 网关忽略 stream:true 返回普通 JSON 的兼容
                if (content.Length == 0 && !sawSseData)
                {
                    try
                    {
                        var parsed = ParseChatCompletionContent(raw.ToArray());
                        if (!string.IsNullOrWhiteSpace(parsed))
                        {
                            content.Append(parsed);
                            hadDelta = true;
                            onContentDelta?.Invoke(parsed);
                            if (commandParser is not null)
                            {
                                var fallbackEvents = commandParser.Consume(parsed);
                                fallbackEvents = fallbackEvents.Concat(commandParser.Finish()).ToList();
                                await DrainAsync(fallbackEvents).ConfigureAwait(false);
                            }
                        }
                    }
                    catch (ModelException) { throw; }
                    catch { }
                }
                if (string.IsNullOrWhiteSpace(content.ToString()))
                {
                    if (finishReason == "length")
                        throw new ModelException(ModelErrorKind.InvalidResponse, "模型输出因 max_tokens 截断导致 content 为空，请提高 max_tokens 或缩短输入");
                    throw new ModelException(ModelErrorKind.EmptyContent, "API 返回的 content 为空");
                }
                if (parserError is not null)
                    throw new ModelException(ModelErrorKind.ActionParse, parserError);
                return new ModelStreamReply(content.ToString(), finishReason, reasoningChars, started.Elapsed, status);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw new ModelException(ModelErrorKind.Cancelled, "模型请求已取消（任务已停止）");
            }
            catch (ModelException ex)
            {
                if (hadDelta) throw;
                if ((ex.Kind == ModelErrorKind.Transport || (ex.Kind == ModelErrorKind.HttpError && ((ex.HttpStatus ?? 0) == 429 || (ex.HttpStatus ?? 0) >= 500))) && attempt < _config.MaxRetries)
                {
                    lastError = ex;
                    onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, ex.Message, 500 * (1 << attempt)));
                    continue;
                }
                throw;
            }
            catch (OperationCanceledException)
            {
                if (hadDelta) throw new ModelException(ModelErrorKind.Transport, "模型请求超时（已收到部分内容，不重试）");
                lastError = new ModelException(ModelErrorKind.Transport, "模型请求超时");
                if (attempt < _config.MaxRetries)
                {
                    onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, "超时", 500 * (1 << attempt)));
                    continue;
                }
                throw lastError;
            }
            catch (Exception ex)
            {
                var msg = AppConfig.SanitizeForLog(ex.Message, _config.ApiKey);
                if (hadDelta) throw new ModelException(ModelErrorKind.Transport, $"网络请求失败: {msg}");
                lastError = new ModelException(ModelErrorKind.Transport, $"网络请求失败: {msg}");
                if (attempt < _config.MaxRetries)
                {
                    onEvent?.Invoke(new ModelRequestEvent(ModelRequestEventKind.Retrying, attempt + 1, maxAttempts, msg, 500 * (1 << attempt)));
                    continue;
                }
                throw lastError;
            }
        }
        throw lastError ?? new ModelException(ModelErrorKind.Transport, "未知错误");
    }

    private static void ProcessSsePayload(string payload, StringBuilder content, ref int reasoningChars,
        ref string? finishReason, Action<string> onDelta)
    {
        var trimmed = payload.Trim();
        if (trimmed.Length == 0) return;
        JsonDocument doc;
        try { doc = JsonDocument.Parse(trimmed); }
        catch (JsonException ex)
        {
            throw new ModelException(ModelErrorKind.InvalidResponse, $"流式数据不是有效 JSON: {ex.Message}");
        }
        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                throw new ModelException(ModelErrorKind.InvalidResponse, "流式数据顶层不是对象");
            if (root.TryGetProperty("error", out var err))
            {
                var msg = err.ValueKind == JsonValueKind.Object && err.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String
                    ? m.GetString() ?? err.ToString()
                    : err.ToString();
                throw new ModelException(ModelErrorKind.InvalidResponse, $"模型流式错误: {msg}");
            }
            if (!root.TryGetProperty("choices", out var choices) || choices.ValueKind != JsonValueKind.Array || choices.GetArrayLength() == 0) return;
            var choice = choices[0];
            if (choice.TryGetProperty("finish_reason", out var fr) && fr.ValueKind == JsonValueKind.String)
                finishReason = fr.GetString();
            JsonElement container = default;
            var hasContainer = false;
            if (choice.TryGetProperty("delta", out var delta) && delta.ValueKind == JsonValueKind.Object) { container = delta; hasContainer = true; }
            else if (choice.TryGetProperty("message", out var message) && message.ValueKind == JsonValueKind.Object) { container = message; hasContainer = true; }
            if (!hasContainer) return;
            if (container.TryGetProperty("reasoning", out var r1) && r1.ValueKind == JsonValueKind.String)
                reasoningChars += (r1.GetString() ?? "").Length;
            if (container.TryGetProperty("reasoning_content", out var r2) && r2.ValueKind == JsonValueKind.String)
                reasoningChars += (r2.GetString() ?? "").Length;
            var piece = ExtractContentText(container);
            if (!string.IsNullOrEmpty(piece))
            {
                content.Append(piece);
                onDelta(piece);
            }
        }
    }
}
