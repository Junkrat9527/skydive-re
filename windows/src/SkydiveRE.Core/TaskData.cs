using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SkydiveRE.Core;

public sealed record PendingSteeringItem
{
    public string Text { get; init; } = "";
    public DateTimeOffset QueuedAt { get; init; } = DateTimeOffset.UtcNow;
    public string Source { get; init; } = "voice";
}

public static class TaskStepBudget
{
    public const int Unlimited = int.MaxValue;
    public static bool IsUnlimited(int maxSteps) => maxSteps >= Unlimited / 2;
    public static string ProgressText(int step, int maxSteps) => IsUnlimited(maxSteps) ? $"第 {step} 轮（无上限）" : $"第 {step}/{maxSteps} 轮";
    public static string StepCountText(int step, int maxSteps) => IsUnlimited(maxSteps) ? $"{step}/∞ 步" : $"{step}/{maxSteps} 步";
    public static string LimitText(int maxSteps) => IsUnlimited(maxSteps) ? "无上限" : maxSteps.ToString();
}

public sealed record TaskCheckpoint
{
    public const string StatusRunning = "running";
    public const string StatusPaused = "paused";
    public const string StatusInterrupted = "interrupted";
    public const string StatusStopped = "stopped";
    public const string StatusFailed = "failed";
    public const string StatusBlocked = "blocked";
    public const string StatusMaxSteps = "max_steps";
    public const string StatusCompleted = "completed";

    public string ID { get; init; } = Guid.NewGuid().ToString();
    public Guid? TaskID { get; init; }
    public string Prompt { get; init; } = "";
    public int Step { get; init; }
    public int NextStep { get; init; } = 1;
    public int TotalSteps { get; init; } = 24;
    public List<string> History { get; init; } = new();
    public List<ConversationEntry> Conversation { get; init; } = new();
    public string LastActionSummary { get; init; } = "";
    public string? PendingSteering { get; init; }
    public List<PendingSteeringItem> PendingSteeringItems { get; init; } = new();
    public string? TaskOrigin { get; init; }
    public List<Guid> LinkedNoteIDs { get; init; } = new();
    public bool DryRun { get; init; }
    public bool? AutoSafetyReviewEnabled { get; init; }
    public string? SafetyReviewStrictness { get; init; }
    public double? ConfirmationTimeoutSeconds { get; init; }
    public string Status { get; init; } = StatusRunning;
    public bool WasPaused { get; init; }
    public DateTimeOffset CreatedAt { get; init; } = DateTimeOffset.UtcNow;
    public DateTimeOffset UpdatedAt { get; init; } = DateTimeOffset.UtcNow;

    [JsonIgnore]
    public bool IsTerminal => Status is StatusCompleted or StatusStopped or StatusFailed or StatusBlocked or StatusMaxSteps;

    public TaskCheckpoint Normalize()
    {
        var items = PendingSteeringItems.Where(i => !string.IsNullOrWhiteSpace(i.Text)).ToList();
        var legacy = PendingSteering?.Trim();
        if (!string.IsNullOrWhiteSpace(legacy) && (items.Count == 0 || items[^1].Text != legacy))
            items.Add(new PendingSteeringItem { Text = legacy, Source = "legacy" });
        var conv = Conversation.Count > 0 ? Conversation : new List<ConversationEntry>();
        var history = History.Count > 0 ? History : new List<string>();
        if (conv.Count == 0 && history.Count > 0)
        {
            var importer = new LocalConversation();
            importer.ImportLegacyHistory(history);
            conv = importer.Entries.ToList();
        }
        return this with
        {
            Step = Math.Max(0, Step),
            NextStep = Math.Max(1, Math.Max(0, Step) + 1),
            TotalSteps = Math.Max(1, TotalSteps),
            PendingSteeringItems = items,
            PendingSteering = items.Count > 0 ? items[^1].Text : null,
            Conversation = conv,
            History = history
        };
    }
}

public sealed class TaskCheckpointStore
{
    private const int MaxCheckpoints = 200;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
        Converters = { new JsonStringEnumConverter() }
    };
    private readonly string _path;
    private readonly object _lock = new();

    public TaskCheckpointStore(string? path = null) => _path = path ?? AppPaths.CheckpointsFile;

    public static IReadOnlyList<TaskCheckpoint> ReadAllFrom(string path)
    {
        try
        {
            if (!File.Exists(path)) return Array.Empty<TaskCheckpoint>();
            var doc = JsonSerializer.Deserialize<CheckpointFile>(File.ReadAllText(path), JsonOptions);
            return doc?.Checkpoints?.Select(c => c.Normalize()).OrderByDescending(c => c.UpdatedAt).ToList() ?? new List<TaskCheckpoint>();
        }
        catch { return Array.Empty<TaskCheckpoint>(); }
    }

    public IReadOnlyList<TaskCheckpoint> All() { lock (_lock) return ReadAllFrom(_path); }
    public TaskCheckpoint? LoadLatest() => All().FirstOrDefault();
    public TaskCheckpoint? Load(string id) => All().FirstOrDefault(c => c.ID == id);
    public TaskCheckpoint? LoadForTask(Guid taskId) => All().FirstOrDefault(c => c.TaskID == taskId);

    public void Save(TaskCheckpoint checkpoint)
    {
        lock (_lock)
        {
            var all = ReadAllFrom(_path).ToList();
            all.RemoveAll(c => c.ID == checkpoint.ID);
            all.Insert(0, checkpoint.Normalize() with { UpdatedAt = DateTimeOffset.UtcNow });
            while (all.Count > MaxCheckpoints) all.RemoveAt(all.Count - 1);
            Persist(all);
        }
    }

    public void Remove(string id)
    {
        lock (_lock)
        {
            var all = ReadAllFrom(_path).Where(c => c.ID != id).ToList();
            Persist(all);
        }
    }

    public void RemoveForTask(Guid taskId)
    {
        lock (_lock) Persist(ReadAllFrom(_path).Where(c => c.TaskID != taskId).ToList());
    }

    public void Clear() { lock (_lock) Persist(new List<TaskCheckpoint>()); }

    public int MarkRunningInterrupted()
    {
        lock (_lock)
        {
            var all = ReadAllFrom(_path).ToList();
            var count = 0;
            for (var i = 0; i < all.Count; i++)
                if (all[i].Status == TaskCheckpoint.StatusRunning)
                {
                    all[i] = all[i] with
                    {
                        Status = TaskCheckpoint.StatusInterrupted,
                        WasPaused = true,
                        UpdatedAt = DateTimeOffset.UtcNow
                    };
                    count++;
                }
            if (count > 0) Persist(all);
            return count;
        }
    }

    public TaskCheckpoint? PrepareResume(string? id = null, Guid? taskId = null, int extendSteps = 5)
    {
        lock (_lock)
        {
            var all = ReadAllFrom(_path).ToList();
            var index = id is not null ? all.FindIndex(c => c.ID == id)
                : taskId is not null ? all.FindIndex(c => c.TaskID == taskId)
                : all.FindIndex(c => c.Status != TaskCheckpoint.StatusCompleted);
            if (index < 0) return null;
            var c = all[index];
            if (c.Status == TaskCheckpoint.StatusMaxSteps)
            {
                c = c with
                {
                    TotalSteps = TaskStepBudget.IsUnlimited(c.TotalSteps) ? c.TotalSteps : c.TotalSteps + Math.Max(1, extendSteps),
                    Status = TaskCheckpoint.StatusRunning,
                    WasPaused = false,
                    UpdatedAt = DateTimeOffset.UtcNow
                };
                all[index] = c;
                Persist(all);
            }
            return c.Normalize();
        }
    }

    private void Persist(List<TaskCheckpoint> checkpoints)
    {
        var dir = Path.GetDirectoryName(_path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tmp = _path + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(new CheckpointFile { Checkpoints = checkpoints }, JsonOptions), new UTF8Encoding(false));
        File.Move(tmp, _path, overwrite: true);
    }

    private sealed class CheckpointFile
    {
        public int Version { get; set; } = 1;
        public List<TaskCheckpoint> Checkpoints { get; set; } = new();
    }
}

public enum ConversationRole { User, Assistant }

public sealed record ConversationEntry
{
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public ConversationRole Role { get; init; }
    public string Kind { get; init; } = "";
    public string Text { get; init; } = "";
}

/// <summary>本地滚动多轮会话：只存文本，不存历史截图；当前轮实时附带最新截图。</summary>
public sealed class LocalConversation
{
    private readonly List<ConversationEntry> _entries = new();
    public int MaxEntries { get; }
    public int MaxCharsPerEntry { get; }
    public int MaxTotalChars { get; }
    public IReadOnlyList<ConversationEntry> Entries => _entries;

    public LocalConversation(int maxEntries = 16, int maxCharsPerEntry = 1200, int maxTotalChars = 12000,
        IEnumerable<ConversationEntry>? entries = null)
    {
        MaxEntries = Math.Max(1, maxEntries);
        MaxCharsPerEntry = Math.Max(8, maxCharsPerEntry);
        MaxTotalChars = Math.Max(32, maxTotalChars);
        if (entries is not null)
            foreach (var e in entries) Append(e.Text, e.Role, e.Kind);
    }

    public void ImportLegacyHistory(IReadOnlyList<string> lines)
    {
        if (lines.Count == 0) return;
        var trimmed = new SessionHistory();
        foreach (var line in lines) trimmed.Append(line);
        if (trimmed.PromptText.Length == 0) return;
        Append("之前轮次的执行记录（旧检查点兼容，已裁剪）：\n" + trimmed.PromptText, ConversationRole.User, "legacy_history");
    }

    public void Append(string? rawText, ConversationRole role, string kind)
    {
        var cleaned = Clean(rawText ?? "", MaxCharsPerEntry);
        if (cleaned.Length == 0) return;
        _entries.Add(new ConversationEntry { Role = role, Kind = kind, Text = cleaned });
        Trim();
    }

    public void AppendUserObservation(string text, string kind = "observation") => Append(text, ConversationRole.User, kind);
    public void AppendAssistantOutput(string text) => Append(text, ConversationRole.Assistant, "assistant_output");
    public void AppendCommandResult(string text) => Append(text, ConversationRole.User, "command_result");

    public IReadOnlyList<string> Prompts => _entries.Select(e => $"{e.Role.ToString().ToLowerInvariant()}({e.Kind}): {e.Text}").ToList();

    public IReadOnlyList<Dictionary<string, object?>> MessagesPayload()
        => _entries.Select(e => new Dictionary<string, object?>
        {
            ["role"] = e.Role == ConversationRole.User ? "user" : "assistant",
            ["content"] = e.Text
        }).ToList();

    private void Trim()
    {
        while (_entries.Count > MaxEntries) _entries.RemoveAt(0);
        while (TotalChars > MaxTotalChars && _entries.Count > 1) _entries.RemoveAt(0);
        if (TotalChars > MaxTotalChars && _entries.Count > 0)
        {
            var last = _entries[^1];
            var overflow = TotalChars - MaxTotalChars;
            var allowed = Math.Max(40, last.Text.Length - overflow);
            _entries[^1] = last with { Text = last.Text[..Math.Min(allowed, last.Text.Length)] + "…" };
        }
    }

    private int TotalChars => _entries.Sum(e => e.Text.Length);

    private static string Clean(string raw, int maxChars)
    {
        var text = raw.Replace("\r\n", "\n").Trim();
        if (text.Length == 0) return "";
        if (text.Length > maxChars) text = text[..maxChars] + "…";
        return text;
    }
}

public sealed class SessionHistory
{
    public int MaxEntries { get; }
    public int MaxCharsPerEntry { get; }
    public int MaxTotalChars { get; }
    private readonly List<string> _entries = new();
    public IReadOnlyList<string> Entries => _entries;
    public int Count => _entries.Count;
    public int TotalChars => _entries.Sum(e => e.Length);
    public string PromptText => string.Join("\n", _entries);

    public SessionHistory(int maxEntries = 12, int maxCharsPerEntry = 400, int maxTotalChars = 4000)
    {
        MaxEntries = Math.Max(1, maxEntries);
        MaxCharsPerEntry = Math.Max(24, maxCharsPerEntry);
        MaxTotalChars = Math.Max(200, maxTotalChars);
    }

    public void Append(string entry)
    {
        var cleaned = entry.Replace('\r', ' ').Replace('\n', ' ').Trim();
        if (cleaned.Length == 0) return;
        if (cleaned.Length > MaxCharsPerEntry) cleaned = cleaned[..(MaxCharsPerEntry - 1)] + "…";
        _entries.Add(cleaned);
        while (_entries.Count > MaxEntries) _entries.RemoveAt(0);
        while (_entries.Count > 1 && TotalChars > MaxTotalChars) _entries.RemoveAt(0);
        if (_entries.Count == 1 && _entries[0].Length > MaxTotalChars)
            _entries[0] = _entries[0][..Math.Max(1, MaxTotalChars - 1)] + "…";
    }
}

public sealed class SteeringQueue
{
    private readonly object _lock = new();
    private readonly List<PendingSteeringItem> _items = new();
    private readonly Func<DateTimeOffset> _clock;
    public SteeringQueue(Func<DateTimeOffset>? clock = null) => _clock = clock ?? (() => DateTimeOffset.UtcNow);
    public int Count { get { lock (_lock) return _items.Count; } }
    public bool HasPending { get { lock (_lock) return _items.Count > 0; } }
    public string? LastText { get { lock (_lock) return _items.LastOrDefault()?.Text; } }

    public PendingSteeringItem? Enqueue(string text, string source = "voice", DateTimeOffset? at = null)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0) return null;
        var s = string.IsNullOrWhiteSpace(source) ? "unknown" : source.Trim();
        var item = new PendingSteeringItem { Text = trimmed, QueuedAt = at ?? _clock(), Source = s };
        lock (_lock) _items.Add(item);
        return item;
    }

    public IReadOnlyList<PendingSteeringItem> TakeAll()
    {
        lock (_lock)
        {
            var taken = _items.ToList();
            _items.Clear();
            return taken;
        }
    }

    public IReadOnlyList<PendingSteeringItem> Snapshot() { lock (_lock) return _items.ToList(); }
    public void Clear() { lock (_lock) _items.Clear(); }

    public void Replace(IEnumerable<PendingSteeringItem> items)
    {
        lock (_lock) _items.Clear();
        foreach (var i in items)
            if (!string.IsNullOrWhiteSpace(i.Text)) lock (_lock) _items.Add(i);
    }
}

public readonly record struct SteeringInjectionResult(string Prompt, IReadOnlyList<string> HistoryLines, IReadOnlyList<string> AuditLines, bool HasVoiceOrigin);

public static class SteeringInjection
{
    public static string Timestamp(DateTimeOffset date) => date.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ");

    public static SteeringInjectionResult Build(IReadOnlyList<PendingSteeringItem> items, string basePrompt)
    {
        var prompt = basePrompt;
        var history = new List<string>();
        var audit = new List<string>();
        var hasVoice = false;
        foreach (var item in items)
        {
            var text = item.Text.Trim();
            if (text.Length == 0) continue;
            var source = string.IsNullOrEmpty(item.Source) ? "unknown" : item.Source;
            if (source == "voice") hasVoice = true;
            var ts = Timestamp(item.QueuedAt);
            prompt += $"\n\nUser steering while running [{source} @ {ts}]: {text}";
            history.Add($"用户补充指令（{source} @ {ts}）：{text}");
            audit.Add($"{source} steering @ {ts}: {text}");
        }
        return new SteeringInjectionResult(prompt, history, audit, hasVoice);
    }
}

public readonly record struct FrameWaitPlan(bool ShouldWait, double Settle, double Timeout);

public static class TaskLoopPolicy
{
    public static bool NeedsFrameChange(Action action) => action.Kind is
        ActionKind.Click or ActionKind.DoubleClick or ActionKind.RightClick or ActionKind.MiddleClick or
        ActionKind.ClickCount or ActionKind.Drag or ActionKind.DragPath or ActionKind.Scroll or
        ActionKind.Type or ActionKind.Key or ActionKind.Hold or ActionKind.HoldMouse or
        ActionKind.Confirm or ActionKind.Focus or ActionKind.AxPress or ActionKind.AxFocus or
        ActionKind.AxSetValue or ActionKind.AxSelect or ActionKind.AxShowMenu or ActionKind.AxConfirm or
        ActionKind.AxRaiseWindow;

    public static FrameWaitPlan FrameWaitPlanFor(IReadOnlyList<Action> actions)
    {
        var uiActions = actions.Where(NeedsFrameChange).ToList();
        if (uiActions.Count == 0) return new FrameWaitPlan(false, 0, 0);
        var slow = uiActions.Any(a => a.Kind is ActionKind.DragPath or ActionKind.Confirm or ActionKind.Focus or
            ActionKind.AxShowMenu or ActionKind.AxRaiseWindow);
        return slow ? new FrameWaitPlan(true, 0.18, 1.2) : new FrameWaitPlan(true, 0.12, 0.8);
    }

    public static (double MaxAge, double Timeout) FrameAcquisitionPlan(IReadOnlyList<Action> actions, double frameInterval)
    {
        var plan = FrameWaitPlanFor(actions);
        if (plan.ShouldWait) return (1.0, 0.75);
        var interval = Math.Max(0.1, frameInterval);
        return (Math.Max(0.2, Math.Min(0.6, interval * 1.5)), 0.25);
    }
}
