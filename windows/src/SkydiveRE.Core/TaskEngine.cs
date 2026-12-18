using System.Text;

namespace SkydiveRE.Core;

public sealed record CaptureFrame
{
    public byte[] Jpeg { get; init; } = Array.Empty<byte>();
    public int PixelWidth { get; init; }
    public int PixelHeight { get; init; }
    public ScreenshotContext Context { get; init; } = new();
    public FrameFingerprint? Fingerprint { get; init; }
}

public sealed record ExecutionOutcome
{
    public bool Success { get; init; }
    public string Message { get; init; } = "";
    public bool DryRun { get; init; }
    public CaptureFrame? NewFrame { get; init; }
    public static ExecutionOutcome Ok(string message = "") => new() { Success = true, Message = message };
    public static ExecutionOutcome Fail(string message) => new() { Success = false, Message = message };
    public static ExecutionOutcome Dry(string message) => new() { Success = true, DryRun = true, Message = message };
}

public interface IDesktopPlatform
{
    Task<IReadOnlyList<DisplayInfo>> GetDisplaysAsync(CancellationToken ct = default);
    PointD? GetCursorPosition();
    Task<CaptureFrame> CaptureAsync(DisplaySelectionMode mode, string displayUUID, bool includeCursor,
        int maxLongEdge, double jpegQuality, CancellationToken ct = default);
    Task<SafetyContext> GetSafetyContextAsync(CancellationToken ct = default);
    Task<AXContextPayload?> CaptureAccessibilityAsync(int maxChars, CancellationToken ct = default);
    Task<ExecutionOutcome> ExecuteAsync(Action action, bool dryRun, CancellationToken ct = default);
    Task<bool> WaitForFrameChangeAsync(FrameFingerprint reference, double timeout, double interval,
        int maxLongEdge, double jpegQuality, CancellationToken ct = default);
    Task<string?> ClipboardReadAsync(CancellationToken ct = default);
}

public enum TaskRunEventKind
{
    Status,
    ContentDelta,
    ActionStarted,
    ActionFinished,
    ActionBlocked,
    Checkpoint,
    Done,
    Error,
    WaitingForApproval,
    Retry,
    SteeringInjected
}

public sealed record TaskRunEvent(TaskRunEventKind Kind, string? Message = null, string? Status = null,
    Action? Action = null, TaskCheckpoint? Checkpoint = null, bool? Success = null, string? Reasoning = null);

public sealed record TaskRunResult
{
    public string Status { get; init; } = TaskCheckpoint.StatusCompleted;
    public string FinalMessage { get; init; } = "";
    public int StepsCompleted { get; init; }
    public string? CheckpointID { get; init; }
    public bool Paused { get; init; }
    public bool Cancelled { get; init; }
    public bool DryRun { get; init; }
}

public sealed record TaskRunRequest
{
    public string Prompt { get; init; } = "";
    public bool? DryRun { get; init; }
    public int? MaxSteps { get; init; }
    public TaskCheckpoint? Resume { get; init; }
    public SpeechTaskOrigin Origin { get; init; } = SpeechTaskOrigin.Text;
    public IReadOnlyList<Guid>? LinkedNoteIDs { get; init; }
    public string? SelectedDisplayUUID { get; init; }
}

/// <summary>流式任务循环：模型输出边收边解析执行、安全闸门/复核、断点持久化、暂停取消与自适应等待。</summary>
public sealed class TaskEngine
{
    private readonly IDesktopPlatform _platform;
    private readonly WorkspaceStore _workspace;
    private readonly TaskCheckpointStore _checkpoints;
    private readonly ISafetyModelReviewer? _modelReviewer;
    private readonly Func<Action, SafetyReviewFinding, CancellationToken, Task<bool>>? _approvalHandler;
    private readonly Func<AppConfig> _configProvider;
    private readonly Func<SkydiveRESettings> _settingsProvider;
    private readonly object _stateLock = new();
    private readonly TaskCompletionSource _pauseGate = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private volatile bool _pauseRequested;
    private volatile bool _cancelRequested;
    private CancellationTokenSource? _runCts;
    public SteeringQueue Steering { get; } = new();

    public TaskEngine(IDesktopPlatform platform, WorkspaceStore workspace, TaskCheckpointStore checkpoints,
        Func<AppConfig> configProvider, Func<SkydiveRESettings> settingsProvider, ISafetyModelReviewer? modelReviewer = null,
        Func<Action, SafetyReviewFinding, CancellationToken, Task<bool>>? approvalHandler = null)
    {
        _platform = platform;
        _workspace = workspace;
        _checkpoints = checkpoints;
        _configProvider = configProvider;
        _settingsProvider = settingsProvider;
        _modelReviewer = modelReviewer;
        _approvalHandler = approvalHandler;
    }

    public bool IsPaused => _pauseRequested;
    public bool IsCancelled => _cancelRequested;

    public void Pause()
    {
        _pauseRequested = true;
        _pauseGate.TrySetResult();
    }

    public void Resume()
    {
        _pauseRequested = false;
    }

    public void Cancel()
    {
        _cancelRequested = true;
        _pauseRequested = false;
        _pauseGate.TrySetResult();
        try { _runCts?.Cancel(); } catch { }
    }

    public void EnqueueSteering(string text, string source = "voice") => Steering.Enqueue(text, source);

    public async Task<TaskRunResult> RunAsync(TaskRunRequest request, Action<TaskRunEvent>? onEvent = null, CancellationToken externalCt = default)
    {
        var settings = _settingsProvider();
        var config = _configProvider();
        var resume = request.Resume?.Normalize();
        var prompt = string.IsNullOrWhiteSpace(request.Prompt) ? resume?.Prompt ?? "" : request.Prompt;
        if (string.IsNullOrWhiteSpace(prompt))
            return new TaskRunResult { Status = TaskCheckpoint.StatusFailed, FinalMessage = "任务内容为空" };

        var maxSteps = request.MaxSteps ?? resume?.TotalSteps ?? settings.ModelSpeed.DefaultMaxSteps();
        var dryRun = request.DryRun ?? resume?.DryRun ?? settings.DryRunByDefault;
        var taskRecord = _workspace.AddTask(new TaskRecord
        {
            Task = prompt,
            Status = TaskCheckpoint.StatusRunning,
            DryRun = dryRun,
            Steps = resume?.Step ?? 0,
            MaxSteps = maxSteps,
            NoteIDs = (request.LinkedNoteIDs ?? resume?.LinkedNoteIDs ?? new List<Guid>()).ToList()
        });
        var origin = request.Origin;
        if (resume?.TaskOrigin == "voice") origin = SpeechTaskOrigin.Voice;

        var conversation = new LocalConversation(entries: resume?.Conversation ?? new List<ConversationEntry>());
        if (conversation.Entries.Count == 0 && resume?.History is { Count: > 0 })
            conversation.ImportLegacyHistory(resume.History);

        var checkpoint = (resume ?? new TaskCheckpoint
        {
            TaskID = taskRecord.ID,
            Prompt = prompt,
            Step = 0,
            NextStep = 1,
            TotalSteps = maxSteps,
            DryRun = dryRun,
            TaskOrigin = origin == SpeechTaskOrigin.Voice ? "voice" : "text",
            LinkedNoteIDs = taskRecord.NoteIDs,
            AutoSafetyReviewEnabled = settings.AutoSafetyReviewEnabled,
            SafetyReviewStrictness = settings.SafetyReviewStrictness.ToString(),
            ConfirmationTimeoutSeconds = settings.ConfirmationTimeoutSeconds
        }) with
        {
            TaskID = taskRecord.ID,
            Prompt = prompt,
            TotalSteps = maxSteps,
            DryRun = dryRun,
            TaskOrigin = origin == SpeechTaskOrigin.Voice ? "voice" : "text",
            LinkedNoteIDs = taskRecord.NoteIDs.ToList(),
            Status = TaskCheckpoint.StatusRunning,
            WasPaused = false
        };
        checkpoint = checkpoint.Normalize();
        if (resume is not null && checkpoint.Step > 0)
        {
            // 恢复时把上次最后状态作为一条观察注入，避免重复已完成步骤。
            conversation.AppendUserObservation($"从断点恢复：已完成第 {checkpoint.Step} 步，最后动作：{checkpoint.LastActionSummary}。请从下一步继续，不要重复已完成步骤。", "resume");
        }
        Steering.Replace(checkpoint.PendingSteeringItems);
        _checkpoints.Save(checkpoint);
        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Checkpoint, Checkpoint: checkpoint));

        _runCts = CancellationTokenSource.CreateLinkedTokenSource(externalCt);
        var ct = _runCts.Token;
        _cancelRequested = false;
        _pauseRequested = false;
        var createdAt = checkpoint.CreatedAt;
        var step = checkpoint.Step;
        var totalSteps = checkpoint.TotalSteps;
        var history = new List<string>(checkpoint.History);
        var lastActionSummary = checkpoint.LastActionSummary;
        var status = TaskCheckpoint.StatusRunning;
        var finalMessage = "";
        var paused = false;
        var cancelled = false;

        var gate = new SafetyGate();
        var reviewer = new ActionSafetyReviewer(new SafetyReviewConfig(settings.AutoSafetyReviewEnabled, settings.SafetyReviewStrictness),
            settings.AutoSafetyReviewEnabled ? _modelReviewer : null, 2);
        var modelClient = new ModelClient(config);

        async Task WaitIfPausedAsync()
        {
            if (!_pauseRequested) return;
            while (_pauseRequested && !_cancelRequested)
            {
                await Task.WhenAny(_pauseGate.Task, Task.Delay(150, ct)).ConfigureAwait(false);
                if (_pauseRequested && !_cancelRequested)
                {
                    checkpoint = checkpoint with
                    {
                        Status = TaskCheckpoint.StatusPaused,
                        WasPaused = true,
                        Step = step,
                        History = history.ToList(),
                        Conversation = conversation.Entries.ToList(),
                        LastActionSummary = lastActionSummary,
                        UpdatedAt = DateTimeOffset.UtcNow
                    };
                    _checkpoints.Save(checkpoint);
                    onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Status, "已暂停·已保存断点", TaskCheckpoint.StatusPaused, Checkpoint: checkpoint));
                }
                await Task.Delay(250, ct).ConfigureAwait(false);
            }
        }

        try
        {
            while (true)
            {
                ct.ThrowIfCancellationRequested();
                await WaitIfPausedAsync().ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();

                if (!TaskStepBudget.IsUnlimited(totalSteps) && step >= totalSteps)
                {
                    status = TaskCheckpoint.StatusMaxSteps;
                    finalMessage = $"已达到最大步数（{totalSteps}）";
                    break;
                }

                // 注入运行中用户补充指令（FIFO）
                var steeringItems = Steering.TakeAll();
                var steeringPrompt = "";
                if (steeringItems.Count > 0)
                {
                    var injection = SteeringInjection.Build(steeringItems, prompt);
                    prompt = injection.Prompt;
                    steeringPrompt = prompt;
                    foreach (var line in injection.HistoryLines) history.Add(line);
                    conversation.AppendUserObservation("用户运行中补充指令：\n" + string.Join("\n", steeringItems.Select(i => i.Text)), "steering");
                    foreach (var line in injection.AuditLines) _workspace.AppendAudit("steer", line);
                    onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.SteeringInjected, string.Join("\n", steeringItems.Select(i => i.Text))));
                }

                onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Status, "等待模型响应", TaskCheckpoint.StatusRunning));
                // 抓取最新一帧（连续流由平台层缓存；此处走最新帧+回退单帧）
                var frame = await _platform.CaptureAsync(settings.DisplaySelectionMode, settings.DisplayUUID,
                    settings.CompositeVideoCursor, settings.ContinuousCaptureMaxEdge, settings.ContinuousCaptureQuality, ct).ConfigureAwait(false);
                if (frame.Jpeg.Length == 0)
                {
                    status = TaskCheckpoint.StatusFailed;
                    finalMessage = "屏幕抓取失败：未获取到画面（请检查屏幕捕获权限/显示器状态）";
                    break;
                }

                AXContextPayload? ax = null;
                if (settings.AccessibilityContextEnabled && settings.AccessibilityContextMaxChars > 0)
                {
                    try { ax = await _platform.CaptureAccessibilityAsync(settings.AccessibilityContextMaxChars, ct).ConfigureAwait(false); }
                    catch { ax = null; }
                }
                var notes = settings.NotesContextEnabled
                    ? _workspace.NotesContextPayload(taskRecord.ID, request.LinkedNoteIDs, settings.NotesContextIncludeRecent, settings.NotesContextMaxChars)
                    : null;
                var memory = new LocalConversation(entries: conversation.Entries);
                var options = new PromptBuildOptions
                {
                    Task = prompt,
                    ImageJPEG = frame.Jpeg,
                    ImageWidth = frame.PixelWidth,
                    ImageHeight = frame.PixelHeight,
                    Step = step + 1,
                    MaxSteps = totalSteps,
                    History = history.ToList(),
                    CustomInstructions = settings.CustomInstructions,
                    ModelSpeed = settings.ModelSpeed,
                    ReasoningEffort = settings.ReasoningEffort,
                    DisplayContext = frame.Context,
                    NotesContext = notes,
                    AccessibilityContext = ax,
                    Stream = true,
                    Conversation = memory,
                    ScreenshotDescription = $"display={frame.Context.Display.DisplayID} image={frame.PixelWidth}x{frame.PixelHeight}"
                };

                var stepActions = new List<(Action Action, string Result)>();
                var stepIndex = 0;
                var blockReason = "";
                var doneAction = false;
                var mapper = new CoordinateMapper(frame.PixelWidth, frame.PixelHeight, frame.Context.Display.Bounds);
                var safetyContext = await _platform.GetSafetyContextAsync(ct).ConfigureAwait(false);
                reviewer.Reset();
                onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Status, "生成中", TaskCheckpoint.StatusRunning));

                var parserError = "";
                Func<Action, string, Task> onAction = async (rawAction, rawLine) =>
                {
                    var action = mapper.MapAction(rawAction);
                    stepIndex++;
                    onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionStarted, action.Summary, Action: action));

                    // 本地动作类（笔记/批注等）也先过 SafetyGate；只读笔记动作放行
                    var gateDecision = gate.Evaluate(action, stepIndex - 1, stepActions.Count + stepIndex, safetyContext);
                    if (!gateDecision.IsAllowed)
                    {
                        blockReason = gateDecision.Reason ?? "安全闸门拒绝";
                        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionBlocked, blockReason, Action: action, Success: false));
                        history.Add($"[blocked] {action.Summary}: {blockReason}");
                        return;
                    }
                    var review = await reviewer.ReviewAsync(action, ct).ConfigureAwait(false);
                    if (review.IsBlocked)
                    {
                        blockReason = review.Finding?.Reason ?? "安全复核拒绝";
                        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionBlocked, blockReason, Action: action, Success: false));
                        history.Add($"[safety-block] {action.Summary}: {blockReason}");
                        return;
                    }
                    if (review.RequiresUserApproval)
                    {
                        if (_approvalHandler is null)
                        {
                            blockReason = $"需要用户允许一次：{review.Finding?.Reason ?? "高风险动作"}";
                            onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionBlocked, blockReason, Action: action, Success: false));
                            history.Add($"[needs-approval] {action.Summary}: {blockReason}");
                            return;
                        }
                        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.WaitingForApproval,
                            review.Finding?.Reason ?? "高风险动作需要确认", Action: action));
                        bool approved;
                        try
                        {
                            approved = await _approvalHandler(action, review.Finding ?? new SafetyReviewFinding("unknown", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.RequiresApproval, "高风险动作"), ct).ConfigureAwait(false);
                        }
                        catch (OperationCanceledException) { throw; }
                        catch { approved = false; }
                        if (!approved)
                        {
                            blockReason = $"用户未允许：{review.Finding?.Reason ?? "高风险动作"}";
                            onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionBlocked, blockReason, Action: action, Success: false));
                            history.Add($"[denied] {action.Summary}: {blockReason}");
                            return;
                        }
                        history.Add($"[user-approved] {action.Summary}");
                        _workspace.AppendAudit("approval", $"用户允许一次：{action.Summary} ({review.Finding?.Reason})");
                    }

                    if (action.Kind == ActionKind.Wait)
                    {
                        if (!dryRun)
                            await DelayCancellable(action.DelayMs, ct).ConfigureAwait(false);
                        stepActions.Add((action, dryRun ? $"[dry-run] wait {action.DelayMs}ms" : $"waited {action.DelayMs}ms"));
                        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionFinished, action.Summary, Action: action, Success: true));
                        return;
                    }
                    if (action.Kind == ActionKind.Done)
                    {
                        doneAction = true;
                        finalMessage = action.Text ?? "";
                        stepActions.Add((action, finalMessage));
                        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionFinished, action.Summary, Action: action, Success: true));
                        return;
                    }
                    if (blockReason.Length > 0) return;

                    var outcome = await _platform.ExecuteAsync(action, dryRun, ct).ConfigureAwait(false);
                    stepActions.Add((action, outcome.Message));
                    lastActionSummary = action.Summary;
                    var text = $"{action.Summary} -> {(outcome.DryRun ? "[dry-run] " : "")}{outcome.Message}";
                    history.Add(text);
                    conversation.AppendCommandResult(text);
                    onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ActionFinished, outcome.Message, Action: action, Success: outcome.Success));
                };

                var streamReply = await modelClient.StreamAsync(options,
                    onContentDelta: piece => onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.ContentDelta, piece)),
                    onEvent: ev =>
                    {
                        if (ev.Kind == ModelRequestEventKind.Retrying)
                        {
                            _workspace.AppendConnectionLog("retry", $"第 {ev.Attempt}/{ev.MaxAttempts} 次请求重试：{ev.Reason}");
                            onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Retry, $"请求失败，{ev.DelayMs}ms 后重试（{ev.Reason}）"));
                        }
                    },
                    ct: ct,
                    onAction: onAction).ConfigureAwait(false);

                // 最终输出写入本地会话
                var assistantOutput = streamReply.Content;
                if (!string.IsNullOrWhiteSpace(assistantOutput))
                    conversation.AppendAssistantOutput(assistantOutput);

                if (blockReason.Length > 0)
                {
                    status = TaskCheckpoint.StatusBlocked;
                    finalMessage = blockReason;
                    break;
                }
                if (doneAction)
                {
                    status = TaskCheckpoint.StatusCompleted;
                    break;
                }
                if (streamReply.Truncated)
                {
                    status = TaskCheckpoint.StatusFailed;
                    finalMessage = "模型输出被截断（finish_reason=length/content_filter），已停止执行不完整尾部";
                    break;
                }
                if (stepActions.Count == 0)
                {
                    status = TaskCheckpoint.StatusFailed;
                    finalMessage = "模型未输出可执行动作";
                    break;
                }

                step++;
                // 自动保存断点（每步执行后）
                checkpoint = checkpoint with
                {
                    Step = step,
                    NextStep = step + 1,
                    Prompt = prompt,
                    History = history.ToList(),
                    Conversation = conversation.Entries.ToList(),
                    LastActionSummary = lastActionSummary,
                    Status = TaskCheckpoint.StatusRunning,
                    UpdatedAt = DateTimeOffset.UtcNow
                };
                _checkpoints.Save(checkpoint);
                onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Checkpoint, Checkpoint: checkpoint));
                _workspace.UpdateTask(taskRecord.ID, t => t with
                {
                    Status = TaskCheckpoint.StatusRunning,
                    Steps = step,
                    Summary = lastActionSummary
                });

                // 自适应等待界面变化
                var waitPlan = TaskLoopPolicy.FrameWaitPlanFor(stepActions.Select(s => s.Action).ToList());
                if (waitPlan.ShouldWait && frame.Fingerprint is not null)
                {
                    onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Status, "执行中", TaskCheckpoint.StatusRunning));
                    await _platform.WaitForFrameChangeAsync(frame.Fingerprint, waitPlan.Timeout, 0.15,
                        settings.ContinuousCaptureMaxEdge, settings.ContinuousCaptureQuality, ct).ConfigureAwait(false);
                }
            }
        }
        catch (OperationCanceledException) when (_cancelRequested || externalCt.IsCancellationRequested)
        {
            cancelled = true;
            status = TaskCheckpoint.StatusStopped;
            finalMessage = "任务已停止";
        }
        catch (ModelException ex)
        {
            if (ex.Kind == ModelErrorKind.Cancelled)
            {
                cancelled = true;
                status = TaskCheckpoint.StatusStopped;
                finalMessage = ex.Message;
            }
            else
            {
                status = TaskCheckpoint.StatusFailed;
                finalMessage = ex.Message;
            }
        }
        catch (Exception ex)
        {
            status = TaskCheckpoint.StatusFailed;
            finalMessage = AppConfig.SanitizeForLog(ex.Message, config.ApiKey);
        }
        finally
        {
            _runCts?.Dispose();
            _runCts = null;
        }

        if (_pauseRequested && !cancelled && status != TaskCheckpoint.StatusFailed)
        {
            paused = true;
            status = TaskCheckpoint.StatusPaused;
            finalMessage = string.IsNullOrEmpty(finalMessage) ? "已暂停·已保存断点" : finalMessage;
        }

        checkpoint = checkpoint with
        {
            Step = step,
            NextStep = step + 1,
            TotalSteps = totalSteps,
            Prompt = prompt,
            History = history.ToList(),
            Conversation = conversation.Entries.ToList(),
            LastActionSummary = lastActionSummary,
            Status = status,
            WasPaused = paused,
            PendingSteeringItems = Steering.Snapshot().ToList(),
            PendingSteering = Steering.LastText,
            UpdatedAt = DateTimeOffset.UtcNow
        };
        _checkpoints.Save(checkpoint);
        _workspace.UpdateTask(taskRecord.ID, t => t with { Status = status, Steps = step, Summary = string.IsNullOrEmpty(finalMessage) ? lastActionSummary : finalMessage });
        _workspace.AppendAudit("task", $"status={status} steps={step} summary={AppConfig.SanitizeForLog(finalMessage, config.ApiKey)}");
        onEvent?.Invoke(new TaskRunEvent(TaskRunEventKind.Done, finalMessage, status, Checkpoint: checkpoint));

        var result = new TaskRunResult
        {
            Status = status,
            FinalMessage = finalMessage,
            StepsCompleted = step,
            CheckpointID = checkpoint.ID,
            Paused = paused,
            Cancelled = cancelled,
            DryRun = dryRun
        };

        // 语音朗读策略由 UI 层调用 SpeechTextSanitizer / SpeechOutputPolicyEvaluator；此处仅触发事件
        _ = createdAt;
        _ = finalMessage;
        return result;
    }

    private static async Task DelayCancellable(int ms, CancellationToken ct)
    {
        var remaining = Math.Max(0, ms);
        while (remaining > 0)
        {
            var slice = Math.Min(remaining, 50);
            await Task.Delay(slice, ct).ConfigureAwait(false);
            remaining -= slice;
        }
    }
}
