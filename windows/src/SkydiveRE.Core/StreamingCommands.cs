using System.Text;

namespace SkydiveRE.Core;

public enum SSEEventKind
{
    Data,
    Done
}

public readonly record struct SSEEvent(SSEEventKind Kind, string? Data);

/// <summary>纯逻辑 Server-Sent Events 解析器：支持多行 data、空行分隔、注释、事件字段与跨 chunk 分片。</summary>
public sealed class SSEParser
{
    private readonly List<byte> _lineBuffer = new();
    private readonly List<string> _dataLines = new();
    private string? _lastEventName;

    public int IgnoredLines { get; private set; }

    public IReadOnlyList<SSEEvent> Feed(ReadOnlySpan<byte> chunk)
    {
        var events = new List<SSEEvent>();
        foreach (var b in chunk)
        {
            _lineBuffer.Add(b);
            if (b == 0x0A)
            {
                var lineBytes = _lineBuffer.ToArray();
                _lineBuffer.Clear();
                var len = lineBytes.Length;
                if (len > 0 && lineBytes[len - 1] == 0x0A) len--;
                if (len > 0 && lineBytes[len - 1] == 0x0D) len--;
                var line = Encoding.UTF8.GetString(lineBytes, 0, len);
                events.AddRange(Process(line));
            }
        }
        return events;
    }

    public IReadOnlyList<SSEEvent> FeedLine(string line) => Process(line);

    /// <summary>流结束时冲刷未以换行结尾的行；SSE 规范要求未空行分隔的数据不派发，这里保守丢弃未完成事件。</summary>
    public IReadOnlyList<SSEEvent> Finish()
    {
        if (_lineBuffer.Count > 0)
        {
            var bytes = _lineBuffer.ToArray();
            _lineBuffer.Clear();
            var len = bytes.Length;
            if (len > 0 && bytes[len - 1] == 0x0D) len--;
            _ = Process(Encoding.UTF8.GetString(bytes, 0, len));
        }
        _dataLines.Clear();
        _lastEventName = null;
        return Array.Empty<SSEEvent>();
    }

    private List<SSEEvent> Process(string rawLine)
    {
        var line = rawLine.EndsWith('\r') ? rawLine[..^1] : rawLine;
        if (line.Length == 0)
        {
            if (_dataLines.Count == 0)
            {
                _lastEventName = null;
                return new List<SSEEvent>();
            }
            var payload = string.Join("\n", _dataLines);
            var trimmed = payload.Trim();
            _dataLines.Clear();
            _lastEventName = null;
            if (trimmed == "[DONE]") return new List<SSEEvent> { new(SSEEventKind.Done, null) };
            return new List<SSEEvent> { new(SSEEventKind.Data, payload) };
        }
        if (line.StartsWith(':'))
        {
            IgnoredLines++;
            return new List<SSEEvent>();
        }
        var colon = line.IndexOf(':');
        if (colon < 0)
        {
            if (line == "data") _dataLines.Add("");
            else if (line.StartsWith("event")) _lastEventName = "";
            else IgnoredLines++;
            return new List<SSEEvent>();
        }
        var field = line[..colon];
        var value = line[(colon + 1)..];
        if (value.StartsWith(' ')) value = value[1..];
        switch (field)
        {
            case "data": _dataLines.Add(value); break;
            case "event": _lastEventName = value; break;
            case "id":
            case "retry": break;
            default: IgnoredLines++; break;
        }
        return new List<SSEEvent>();
    }
}

public enum CommandEventKind
{
    Action,
    ParseError
}

public sealed record CommandStreamEvent
{
    public CommandEventKind Kind { get; init; }
    public Action? Action { get; init; }
    public string? RawLine { get; init; }
    public string? Error { get; init; }

    public static CommandStreamEvent ForAction(Action action, string rawLine)
        => new() { Kind = CommandEventKind.Action, Action = action, RawLine = rawLine };

    public static CommandStreamEvent ForError(string message)
        => new() { Kind = CommandEventKind.ParseError, Error = message };
}

/// <summary>
/// 处理模型流式输出：优先行命令逐行边收边产出；首字符为 JSON 时切换旧 JSON 解析兼容。
/// 解析失败不会静默执行：记录明确错误并在流结束/无已产出动作时报告（若全文实际是 JSON 则回退 JSON）。
/// </summary>
public sealed class StreamingCommandParser
{
    private enum Mode { Undecided, Line, Json }

    private Mode _mode = Mode.Undecided;
    private string _decisionBuffer = "";
    private string _lineBuffer = "";
    private string _raw = "";
    private bool _aborted;
    private string? _pendingError;
    private int _emittedActionCount;
    private bool _finished;

    public string RawContent => _raw;
    public int EmittedActions => _emittedActionCount;

    public void Reset()
    {
        _mode = Mode.Undecided;
        _decisionBuffer = "";
        _lineBuffer = "";
        _raw = "";
        _aborted = false;
        _pendingError = null;
        _emittedActionCount = 0;
        _finished = false;
    }

    public IReadOnlyList<CommandStreamEvent> Consume(string delta)
    {
        if (_finished || string.IsNullOrEmpty(delta)) return Array.Empty<CommandStreamEvent>();
        _raw += delta;
        if (_aborted) return Array.Empty<CommandStreamEvent>();
        switch (_mode)
        {
            case Mode.Json:
                return Array.Empty<CommandStreamEvent>();
            case Mode.Line:
                _lineBuffer += delta;
                return DrainLines();
            default:
                _decisionBuffer += delta;
                return DecideIfPossible();
        }
    }

    /// <summary>`truncated=true` 表示上游 finish_reason 为 length/content_filter：禁止执行末尾未换行/半截命令。</summary>
    public IReadOnlyList<CommandStreamEvent> Finish(bool truncated = false)
    {
        if (_finished) return Array.Empty<CommandStreamEvent>();
        _finished = true;
        if (truncated)
        {
            _lineBuffer = "";
            _decisionBuffer = "";
            _aborted = true;
            const string message = "模型输出被截断（finish_reason=length/content_filter），已停止执行不完整尾部";
            _pendingError = message;
            return new[] { CommandStreamEvent.ForError(message) };
        }
        var events = new List<CommandStreamEvent>();
        switch (_mode)
        {
            case Mode.Undecided:
            {
                var trimmed = _decisionBuffer.Trim();
                if (trimmed.Length == 0) return events;
                if (trimmed.StartsWith('{') || trimmed.StartsWith('[') ||
                    trimmed.StartsWith("```json", StringComparison.OrdinalIgnoreCase))
                {
                    _mode = Mode.Json;
                }
                else
                {
                    _decisionBuffer = StripFenceHeader(_decisionBuffer);
                    _mode = Mode.Line;
                    _lineBuffer += _decisionBuffer;
                    _decisionBuffer = "";
                    events.AddRange(DrainLines());
                }
                break;
            }
            case Mode.Line:
            {
                if (!_aborted && _lineBuffer.Length > 0)
                {
                    var line = _lineBuffer;
                    _lineBuffer = "";
                    events.AddRange(ProcessLine(line));
                }
                break;
            }
            case Mode.Json:
                break;
        }

        if (_aborted)
        {
            if (_emittedActionCount == 0 && TryJsonFallback(out var jsonActions) && jsonActions.Count > 0)
            {
                for (var i = 0; i < jsonActions.Count; i++)
                    events.Add(CommandStreamEvent.ForAction(jsonActions[i], i == 0 ? Preview(_raw) : $"json[{i}]"));
                _emittedActionCount += jsonActions.Count;
                _aborted = false;
                _pendingError = null;
            }
            else if (_pendingError is not null)
            {
                events.Add(CommandStreamEvent.ForError(_pendingError));
            }
            return events;
        }

        if (_mode == Mode.Json)
        {
            if (TryJsonFallback(out var actions) && actions.Count > 0)
            {
                for (var i = 0; i < actions.Count; i++)
                    events.Add(CommandStreamEvent.ForAction(actions[i], i == 0 ? Preview(_raw) : $"json[{i}]"));
                _emittedActionCount += actions.Count;
            }
            else if (_emittedActionCount == 0)
            {
                events.Add(CommandStreamEvent.ForError(_pendingError ?? "模型输出不是有效 JSON 动作数组"));
            }
        }
        if (!_aborted && _emittedActionCount == 0 && _raw.Trim().Length > 0 &&
            !events.Any(e => e.Kind == CommandEventKind.ParseError))
        {
            events.Add(CommandStreamEvent.ForError(_pendingError ?? "模型输出未包含可执行动作或有效 JSON"));
        }
        return events;
    }

    private IReadOnlyList<CommandStreamEvent> DecideIfPossible()
    {
        var trimmedLeading = _decisionBuffer.TrimStart();
        if (trimmedLeading.Length == 0) return Array.Empty<CommandStreamEvent>();
        var first = trimmedLeading[0];
        if (first == '{' || first == '[')
        {
            _mode = Mode.Json;
            _decisionBuffer = "";
            return Array.Empty<CommandStreamEvent>();
        }
        if (first == '`' || first == '#' || first == '/')
        {
            var newline = _decisionBuffer.IndexOf('\n');
            if (newline < 0) return Array.Empty<CommandStreamEvent>();
            var header = _decisionBuffer[..(newline + 1)].Trim().ToLowerInvariant();
            if (header.StartsWith("```", StringComparison.Ordinal))
            {
                _decisionBuffer = _decisionBuffer[(newline + 1)..];
                if (header.Contains("json"))
                {
                    _mode = Mode.Json;
                    _decisionBuffer = "";
                }
                else
                {
                    _mode = Mode.Line;
                    _lineBuffer += _decisionBuffer;
                    _decisionBuffer = "";
                    return DrainLines();
                }
                return Array.Empty<CommandStreamEvent>();
            }
            _mode = Mode.Line;
            _lineBuffer += _decisionBuffer;
            _decisionBuffer = "";
            return DrainLines();
        }
        _mode = Mode.Line;
        _lineBuffer += _decisionBuffer;
        _decisionBuffer = "";
        return DrainLines();
    }

    private IReadOnlyList<CommandStreamEvent> DrainLines()
    {
        var events = new List<CommandStreamEvent>();
        while (!_aborted)
        {
            var newline = _lineBuffer.IndexOf('\n');
            if (newline < 0) break;
            var line = _lineBuffer[..newline];
            _lineBuffer = _lineBuffer[(newline + 1)..];
            if (line.EndsWith('\r')) line = line[..^1];
            events.AddRange(ProcessLine(line));
        }
        return events;
    }

    private IReadOnlyList<CommandStreamEvent> ProcessLine(string line)
    {
        if (_aborted) return Array.Empty<CommandStreamEvent>();
        var trimmed = line.Trim();
        if (trimmed.Length == 0 || trimmed.StartsWith("```", StringComparison.Ordinal) ||
            trimmed.StartsWith("#", StringComparison.Ordinal) || trimmed.StartsWith("//", StringComparison.Ordinal))
            return Array.Empty<CommandStreamEvent>();
        try
        {
            var actions = LineCommandParser.Parse(line);
            var events = new List<CommandStreamEvent>();
            foreach (var action in actions)
            {
                _emittedActionCount++;
                events.Add(CommandStreamEvent.ForAction(action, trimmed));
            }
            return events;
        }
        catch (Exception ex)
        {
            _aborted = true;
            _pendingError = ex.Message;
            return Array.Empty<CommandStreamEvent>();
        }
    }

    private bool TryJsonFallback(out IReadOnlyList<Action> actions)
    {
        actions = Array.Empty<Action>();
        var trimmed = _raw.Trim();
        if (trimmed.Length == 0) return false;
        try
        {
            var parsed = ActionParser.Parse(trimmed);
            if (parsed.Count == 0) return false;
            actions = parsed;
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static string StripFenceHeader(string text)
    {
        if (!text.StartsWith("```", StringComparison.Ordinal)) return text;
        var newline = text.IndexOf('\n');
        if (newline < 0) return "";
        return text[(newline + 1)..];
    }

    private static string Preview(string text)
    {
        var trimmed = text.Trim();
        return trimmed.Length > 80 ? trimmed[..80] + "…" : trimmed;
    }
}
